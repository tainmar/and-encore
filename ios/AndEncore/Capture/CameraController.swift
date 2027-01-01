import AndEncoreKit
@preconcurrency import AVFoundation
import SwiftUI
import UIKit

/// A camera that films for a second or two and stops by itself.
final class CameraController: NSObject, ObservableObject, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    @Published private(set) var position: AVCaptureDevice.Position = .front
    @Published private(set) var isAuthorized = false
    /// The person said no (or a parent/MDM did): the view offers a way to Settings instead of a black box.
    @Published private(set) var accessDenied = false
    /// From the tap until the file is there.
    @Published private(set) var isBusy = false
    /// While it films, which starts a moment after the tap.
    @Published private(set) var isFilming = false

    private let output = AVCaptureMovieFileOutput()
    private let queue = DispatchQueue(label: "land.procrastination.and-encore.camera")
    private var continuation: CheckedContinuation<URL?, Never>?
    @MainActor private var device: AVCaptureDevice?
    /// Knows which way up the phone is. It has to live as long as the camera: a new one starts out guessing.
    @MainActor private var rotation: AVCaptureDevice.RotationCoordinator?
    @MainActor weak var previewLayer: AVCaptureVideoPreviewLayer? {
        didSet { followRotation() }
    }

    /// `asksForSound`: whether iOS may bring up its question about the microphone. Without it, clips are silent.
    @MainActor
    func start(asksForSound: Bool = true) async {
        isAuthorized = await AVCaptureDevice.requestAccess(for: .video)
        accessDenied = !isAuthorized
        guard isAuthorized else { return }
        if asksForSound { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        Sound.set(.camera)
        useCamera(at: position)
        queue.async { [self] in session.startRunning() }
    }

    func stop() {
        queue.async { [self] in
            if output.isRecording { output.stopRecording() }
            session.stopRunning()
            Sound.set(.quiet)
        }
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
        followRotation()
        queue.async { [self] in configure(device: device) }
    }

    @MainActor
    private func followRotation() {
        rotation = device.map { AVCaptureDevice.RotationCoordinator(device: $0, previewLayer: previewLayer) }
    }

    /// The file, in a temporary place. Nil when there is nothing to film with (no permission, camera still
    /// starting, or filming already), or when something cut it short, like a phone call.
    @MainActor
    func film(milliseconds: Int) async -> URL? {
        guard isAuthorized, !isBusy else { return nil }
        isBusy = true
        defer {
            isBusy = false
            isFilming = false
        }
        #if targetEnvironment(simulator)
        isFilming = true
        async let pause: Void? = try? Task.sleep(for: .milliseconds(milliseconds))
        let clip = await PaperFace.film(Int.random(in: 0..<PaperFace.count), milliseconds: milliseconds)
        _ = await pause
        return clip
        #else
        // Held sideways, the phone films a wide clip, like iOS's own camera...
        let angle = rotation?.videoRotationAngleForHorizonLevelCapture
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            queue.async { [self] in
                guard session.isRunning, !output.isRecording,
                      let connection = output.connection(with: .video), connection.isEnabled, connection.isActive
                else {
                    DispatchQueue.main.async { self.finish(with: nil) }
                    return
                }
                if let angle, connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
                output.maxRecordedDuration = CMTime(value: CMTimeValue(milliseconds), timescale: 1000)
                output.startRecording(to: Footage.temporaryFile("mov"), recordingDelegate: self)
            }
        }
        #endif
    }

    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo file: URL, from connections: [AVCaptureConnection]) {
        DispatchQueue.main.async { self.isFilming = true }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo file: URL, from connections: [AVCaptureConnection], error: Error?) {
        // Stopping at the longest duration counts as an error too, with a file that is fine...
        let isWhole = error == nil || (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
        if !isWhole { try? FileManager.default.removeItem(at: file) }
        DispatchQueue.main.async { self.finish(with: isWhole ? file : nil) }
    }

    @MainActor
    private func finish(with file: URL?) {
        continuation?.resume(returning: file)
        continuation = nil
    }

    private func configure(device: AVCaptureDevice) {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        // `Sound` decides instead, so that music goes on...
        session.automaticallyConfiguresApplicationAudioSession = false
        session.inputs.forEach(session.removeInput)
        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return }
        session.addInput(input)
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
           let microphone = AVCaptureDevice.default(for: .audio),
           let sound = try? AVCaptureDeviceInput(device: microphone), session.canAddInput(sound) {
            session.addInput(sound)
        }
        session.sessionPreset = session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high

        if !session.outputs.contains(output), session.canAddOutput(output) {
            session.addOutput(output)
            // Fragments are for long recordings that may be cut short...
            output.movieFragmentInterval = .invalid
        }
        if let connection = output.connection(with: .video) {
            if output.availableVideoCodecTypes.contains(.hevc) {
                output.setOutputSettings([AVVideoCodecKey: AVVideoCodecType.hevc], for: connection)
            }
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

/// The camera button. A red ring closes around it while it films, so nobody has to count.
struct Shutter: View {
    @ObservedObject var camera: CameraController
    let milliseconds: Int
    let action: () -> Void
    @State private var progress: CGFloat = 0

    var body: some View {
        Button(action: action) {
            Lens().frame(width: 76)
                .padding(8)
                .overlay {
                    Circle().inset(by: 3).trim(from: 0, to: progress)
                        .stroke(Color.frameRed, lineWidth: 6)
                        .rotationEffect(.degrees(-90))
                }
        }
        .buttonStyle(.tile)
        .disabled(!camera.isAuthorized || camera.isBusy)
        .opacity(camera.isAuthorized ? 1 : 0.35)
        .accessibilityLabel("Take clip")
        .onChange(of: camera.isFilming) { _, isFilming in
            progress = 0
            guard isFilming else { return }
            withAnimation(.linear(duration: Double(milliseconds) / 1000)) { progress = 1 }
        }
        .sensoryFeedback(trigger: camera.isFilming) { _, isFilming in isFilming ? .start : .stop }
    }
}
