import CryptoKit
import LocalAuthentication
import Security
import SwiftUI
import UIKit

enum DeviceTest {
    @MainActor static func run(_ report: Report) {
        report.add("iOS \(UIDevice.current.systemVersion), model \(text("hw.machine") ?? "?")")
        report.add("Memory \(ProcessInfo.processInfo.physicalMemory / 1_048_576) MB")
        report.add("Secure Enclave: \(SecureEnclave.isAvailable ? "yes" : "no")")
        // A value that changes only when the phone restarts. Compare it before and after a restart.
        report.add("Restart marker: \(text("kern.bootsessionuuid").map { String($0.prefix(8)) } ?? "not readable")")
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        let seconds = Double(mach_continuous_time()) * Double(base.numer) / Double(base.denom) / 1e9
        report.add("Seconds since restart, sleep included: \(Int(seconds)); awake only: \(Int(ProcessInfo.processInfo.systemUptime))")
    }

    private static func text(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
        return String(cString: bytes)
    }
}

enum EnclaveTest {
    typealias Key = SecureEnclave.P256.KeyAgreement.PrivateKey

    static func makeKey() throws -> Key {
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, &error) else {
            throw error!.takeRetainedValue()
        }
        return try Key(accessControl: access)
    }

    /// A random point on the curve: about half of all random numbers are one.
    static func randomPoint() -> (P256.KeyAgreement.PublicKey, refused: Int) {
        var refused = 0
        while true {
            let x = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            if let point = try? P256.KeyAgreement.PublicKey(compressedRepresentation: Data([2]) + x) { return (point, refused) }
            refused += 1
        }
    }

    @MainActor static func run(_ report: Report) async {
        do {
            let key = try makeKey()
            let (point, _) = randomPoint()
            let first = try key.sharedSecretFromKeyAgreement(with: point).withUnsafeBytes { Data($0) }
            let again = try Key(dataRepresentation: key.dataRepresentation).sharedSecretFromKeyAgreement(with: point).withUnsafeBytes { Data($0) }
            report.add("Chip: \(first.count) bytes, same answer twice: \(first == again ? "yes" : "NO")")

            var times: [Double] = []
            for _ in 0..<100 {
                let (p, _) = randomPoint()
                let start = ContinuousClock.now
                _ = try key.sharedSecretFromKeyAgreement(with: p)
                times.append((ContinuousClock.now - start) / .milliseconds(1))
            }
            times.sort()
            report.add(String(format: "Chip, 100 calls: middle %.1f ms, fastest %.1f, slowest %.1f", times[50], times[0], times[99]))

            var refused = 0
            for _ in 0..<2000 { refused += randomPoint().refused }
            report.add("Points: 2000 accepted, \(refused) refused (about 2000 expected)")
            let tooBig = Data([2]) + Data(repeating: 0xff, count: 32)
            report.add("A number too big for the curve is refused: \((try? P256.KeyAgreement.PublicKey(compressedRepresentation: tooBig)) == nil ? "yes" : "NO")")

            // How long checking takes for good and bad points, which should look alike.
            var good: [Double] = [], bad: [Double] = []
            for _ in 0..<4000 {
                let x = Data([2]) + SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
                let start = ContinuousClock.now
                let ok = (try? P256.KeyAgreement.PublicKey(compressedRepresentation: x)) != nil
                let took = (ContinuousClock.now - start) / .microseconds(1)
                if ok { good.append(took) } else { bad.append(took) }
            }
            good.sort(); bad.sort()
            report.add(String(format: "Point check: good %.1f µs, bad %.1f µs (middle)", good[good.count / 2], bad[bad.count / 2]))
        } catch {
            report.add("Chip test failed: \(error)")
        }
    }
}

enum BiometricTest {
    private static let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "feature-check", kSecAttrAccount: "test"]

    @MainActor static func run(_ report: Report) async {
        SecItemDelete(query as CFDictionary)
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, nil) else {
            report.add("Face ID: could not make the rule"); return
        }
        var item = query
        item[kSecAttrAccessControl] = access
        item[kSecValueData] = Data("made-up value".utf8)
        let saved = SecItemAdd(item as CFDictionary, nil)
        report.add("Face ID: saved a made-up value: \(name(saved))")
        guard saved == errSecSuccess else { return }
        let context = LAContext()
        context.localizedReason = "Test reading a made-up value."
        var read = query
        read[kSecReturnData] = true
        read[kSecUseAuthenticationContext] = context
        let request = read as CFDictionary
        let (status, size) = await Task.detached { () -> (OSStatus, Int) in
            var out: CFTypeRef?
            let status = SecItemCopyMatching(request, &out)
            return (status, (out as? Data)?.count ?? 0)
        }.value
        report.add("Face ID: read it back: \(name(status)), \(size) bytes")
        SecItemDelete(query as CFDictionary)
    }

    private static func name(_ status: OSStatus) -> String {
        status == errSecSuccess ? "yes" : "no (\(status), \(SecCopyErrorMessageString(status, nil) as String? ?? "?"))"
    }
}

/// Watches what iOS allows after the app leaves the screen.
@MainActor
final class BackgroundTest {
    private var task = UIBackgroundTaskIdentifier.invalid
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?

    func arm(_ report: Report) {
        disarm()
        report.add("Ready. Press the side button, wait 45 seconds, unlock and come back.")
        let key = try? EnclaveTest.makeKey()
        let (point, _) = EnclaveTest.randomPoint()
        let center = NotificationCenter.default
        func on(_ name: Notification.Name, _ action: @escaping @MainActor () -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated(action) })
        }
        on(UIApplication.protectedDataWillBecomeUnavailableNotification) { report.add("iOS says: the phone is locking") }
        on(UIApplication.protectedDataDidBecomeAvailableNotification) { report.add("iOS says: the phone is unlocked") }
        on(UIApplication.userDidTakeScreenshotNotification) { report.add("iOS says: a screenshot was taken") }
        on(UIApplication.didEnterBackgroundNotification) { [weak self] in
            guard let self else { return }
            let left = UIApplication.shared
            self.task = left.beginBackgroundTask { [weak self] in
                report.add("iOS says: time is up")
                self?.disarm()
            }
            report.add(String(format: "Left the screen. Time allowed: %.0f s", min(left.backgroundTimeRemaining, 9999)))
            var ticks = 0
            self.timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                MainActor.assumeIsolated {
                    ticks += 1
                    let chip = key.map { (try? $0.sharedSecretFromKeyAgreement(with: point)) != nil ? "works" : "refused" } ?? "no key"
                    if ticks % 3 == 0 {
                        report.add(String(format: "+%d s: %.0f s left, files %@, chip %@", ticks, min(left.backgroundTimeRemaining, 9999), left.isProtectedDataAvailable ? "open" : "closed", chip))
                    }
                }
            }
        }
        on(UIApplication.willEnterForegroundNotification) { [weak self] in
            report.add("Back on the screen")
            self?.disarm()
        }
    }

    private func disarm() {
        timer?.invalidate(); timer = nil
        observers.forEach(NotificationCenter.default.removeObserver); observers = []
        if task != .invalid { UIApplication.shared.endBackgroundTask(task); task = .invalid }
    }
}
