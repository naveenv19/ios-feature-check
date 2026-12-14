@preconcurrency import AVFoundation
import SwiftUI
import UIKit

/// Shows the camera and takes one photo into memory. Nothing is saved.
struct CameraTest: View {
    @Environment(Report.self) private var report
    @Environment(\.dismiss) private var dismiss
    @State private var camera = Camera()

    var body: some View {
        NavigationStack {
            Preview(session: camera.session).ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .bottom) {
                    Button("Take Photo") { camera.take(report) }.buttonStyle(.borderedProminent).controlSize(.large).padding(30)
                }
                .navigationTitle("Camera").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .task { await camera.start(report) }
        .onDisappear { camera.stop() }
    }
}

private struct Preview: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    }
    let session: AVCaptureSession
    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        let layer = view.layer as! AVCaptureVideoPreviewLayer
        layer.session = session
        layer.videoGravity = .resizeAspectFill
        return view
    }
    func updateUIView(_ view: Surface, context: Context) {}
}

@MainActor
final class Camera: NSObject, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "camera")
    private var report: Report?
    private var pressed = ContinuousClock.now

    func start(_ report: Report) async {
        self.report = report
        guard await AVCaptureDevice.requestAccess(for: .video) else { report.add("Camera: not allowed"); return }
        guard let device = AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back) ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else { report.add("Camera: none found"); return }
        session.beginConfiguration()
        session.sessionPreset = .photo
        if session.canAddInput(input) { session.addInput(input) }
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        let began = ContinuousClock.now
        let (session, queue) = (session, queue)
        await withCheckedContinuation { done in queue.async { session.startRunning(); done.resume() } }
        report.add("Camera: \(device.localizedName) started in \(ms(since: began)) ms")
    }

    func stop() {
        let session = session
        queue.async { session.stopRunning() }
    }

    func take(_ report: Report) {
        guard session.isRunning else { report.add("Camera: not running"); return }
        pressed = .now
        output.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
    }

    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let size = photo.fileDataRepresentation()?.count ?? 0
        let pixels = photo.resolvedSettings.photoDimensions
        let problem = error.map { "\($0)" }
        Task { @MainActor in
            self.report?.add(problem.map { "Camera: failed, \($0)" }
                ?? "Camera: photo \(pixels.width) x \(pixels.height), \(size / 1024) KB in memory, \(self.ms(since: self.pressed)) ms")
        }
    }

    private func ms(since start: ContinuousClock.Instant) -> Int { Int((ContinuousClock.now - start) / .milliseconds(1)) }
}
