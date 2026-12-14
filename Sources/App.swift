import SwiftUI
import UIKit

@main
struct FeatureCheckApp: App {
    @State private var report = Report()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(report)
                .onChange(of: phase) { _, now in report.add("App is now \(now)") }
        }
    }
}

/// Everything the tests found, as plain text on the screen. Nothing is saved or sent.
@MainActor @Observable
final class Report {
    var lines: [String] = []

    func add(_ line: String) {
        let time = Date.now.formatted(date: .omitted, time: .standard)
        lines.append("\(time)  \(line)")
        print(line)
    }
}

struct ContentView: View {
    @Environment(Report.self) private var report
    @State private var busy = false
    @State private var cameraShown = false
    @State private var background = BackgroundTest()

    var body: some View {
        NavigationStack {
            List {
                Section("Tests") {
                    button("1. Phone", "iphone") { DeviceTest.run(report) }
                    button("2. Security Chip", "cpu") { await EnclaveTest.run(report) }
                    button("3. Face ID", "faceid") { await BiometricTest.run(report) }
                    button("4. Camera", "camera") { cameraShown = true }
                    button("5. Background and Lock", "lock") { background.arm(report) }
                }
                Section("Results") {
                    if report.lines.isEmpty { Text("Tap a test.").foregroundStyle(.secondary) }
                    ForEach(Array(report.lines.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.footnote.monospaced()).textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("Feature Check")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Copy Results", systemImage: "doc.on.doc") { UIPasteboard.general.string = report.lines.joined(separator: "\n") }
                }
            }
            .sheet(isPresented: $cameraShown) { CameraTest().environment(report) }
        }
        .task {
            // For the automatic check in the simulator.
            if ProcessInfo.processInfo.arguments.contains("-auto") {
                DeviceTest.run(report)
                await EnclaveTest.run(report)
                report.add("AUTO DONE")
            }
        }
    }

    private func button(_ title: String, _ symbol: String, _ action: @escaping @MainActor () async -> Void) -> some View {
        Button {
            busy = true
            Task { await action(); busy = false }
        } label: {
            Label(title, systemImage: symbol)
        }
        .disabled(busy)
    }
}
