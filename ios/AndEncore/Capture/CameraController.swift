@preconcurrency import AVFoundation
import SwiftUI
import UIKit

final class CameraController: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    @Published private(set) var position: AVCaptureDevice.Position = .front
    @Published private(set) var isAuthorized = false
    /// The person said no (or a parent/MDM did): the view offers a way to Settings instead of a black box.
    @Published private(set) var accessDenied = false
    @Published private(set) var isCapturing = false

    private let output = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "land.procrastination.and-encore.camera")
    private var continuation: CheckedContinuation<Data?, Never>?
    @MainActor private var device: AVCaptureDevice?
    /// The preview on screen, for the angle of the clip.
    @MainActor weak var previewLayer: AVCaptureVideoPreviewLayer?

    @MainActor
    func start() async {
        isAuthorized = await AVCaptureDevice.requestAccess(for: .video)
        accessDenied = !isAuthorized
        guard isAuthorized else { return }
        useCamera(at: position)
        queue.async { [self] in session.startRunning() }
    }

    func stop() {
        queue.async { [self] in session.stopRunning() }
    }

    @MainActor
    func flip() {
        position = position == .front ? .back : .front
        useCamera(at: position)
    }

    @MainActor
    private func useCamera(at position: AVCaptureDevice.Position) {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) else { return }
        self.device = device
        queue.async { [self] in configure(device: device) }
    }

    /// Sensors aren't all mounted the same way: with the phone upright, most need a 90° turn, the front
    /// camera of an iPhone 17 none. The preview's own angle makes the clip match the screen. Asked for
    /// at capture time, because the answer is 0 while the preview isn't on screen yet.
    @MainActor
    private func uprightAngle() -> CGFloat? {
        guard let device, let previewLayer else { return nil }
        return AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
            .videoRotationAngleForHorizonLevelPreview
    }

    /// Nil when there is nothing to capture from (no permission, camera still starting, or a
    /// capture already in flight): `captureClip` raises an Objective-C exception in those cases.
    @MainActor
    func capture() async -> Data? {
        #if targetEnvironment(simulator)
        return PaperFace.clip(Int.random(in: 0..<PaperFace.count))?.jpegData(compressionQuality: 0.9)
        #else
        guard isAuthorized, continuation == nil else { return nil }
        isCapturing = true
        defer { isCapturing = false }
        let angle = uprightAngle()
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            queue.async { [self] in
                guard session.isRunning,
                      let connection = output.connection(with: .video),
                      connection.isEnabled, connection.isActive
                else {
                    DispatchQueue.main.async { self.finish(with: nil) }
                    return
                }
                if let angle, connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
                let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                settings.clipQualityPrioritization = .quality
                output.captureClip(with: settings, delegate: self)
            }
        }
        #endif
    }

    func clipOutput(_ output: AVCapturePhotoOutput, didFinishProcessingClip clip: AVCapturePhoto, error: Error?) {
        let jpeg = error == nil ? clip.fileDataRepresentation() : nil
        DispatchQueue.main.async { self.finish(with: jpeg) }
    }

    @MainActor
    private func finish(with jpeg: Data?) {
        continuation?.resume(returning: jpeg)
        continuation = nil
    }

    private func configure(device: AVCaptureDevice) {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        session.sessionPreset = .clip
        session.inputs.forEach(session.removeInput)
        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return }
        session.addInput(input)

        if !session.outputs.contains(output), session.canAddOutput(output) {
            session.addOutput(output)
            output.maxClipQualityPrioritization = .quality
        }
        if let connection = output.connection(with: .video) {
            // Keep saved selfies mirrored like the preview: people recognize their mirror face. Setting
            // isVideoMirrored while automatic mirroring is on raises an exception, so turn it off first...
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = device.position == .front
            }
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let camera: CameraController

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = camera.session
        view.previewLayer.videoGravity = .resizeAspectFill
        camera.previewLayer = view.previewLayer
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
