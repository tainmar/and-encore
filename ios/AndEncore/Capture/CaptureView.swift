import AndEncoreKit
import AVFoundation
import SwiftUI

/// Camera with the track's guides and an onion skin of the most recent frame, so today's clip
/// lines up with yesterday's before alignment even has to fix it.
struct CaptureView: View {
    private let opened: Track
    /// The first clip is taken before there is a track to put it in, so it goes here instead: with nil
    /// for "later", and whether it is a selfie.
    var onFirstClip: (@MainActor (UIImage?, Bool) async -> Void)?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @StateObject private var camera = CameraController()

    @State private var showGuides = true
    @State private var ghostOpacity = 0.35
    @State private var ghost: UIImage?
    @State private var captured: UIImage?
    /// Of the clip just taken, so that saving it twice doesn't add it twice.
    @State private var clipID = UUID()
    @State private var isSaving = false

    init(track: Track, onFirstClip: (@MainActor (UIImage?, Bool) async -> Void)? = nil) {
        opened = track
        self.onFirstClip = onFirstClip
    }

    private var isFirst: Bool { onFirstClip != nil }
    /// Whoever comes from outside the app may have meant another track, so it can change here.
    private var track: Track {
        let wanted = model.cameraChoice ?? opened
        return model.tracks.first { $0.id == wanted.id } ?? wanted
    }
    private var tracks: [CameraTrack] { isFirst ? [] : model.cameraTracks }

    var body: some View {
        VStack(spacing: 0) {
            if tracks.count > 1 {
                TrackChips(tracks: tracks, selected: track.id) { model.chooseCamera(for: $0.id) }
                    .disabled(isSaving)
                    .padding(.vertical, 12)
            }
            Spacer(minLength: 0)
            ZStack {
                if camera.accessDenied {
                    noAccess
                } else {
                    // Stays under the clip just taken: removing the preview of a running camera sets the
                    // camera up again on the main thread, and nothing is drawn until that is done.
                    CameraPreview(camera: camera)
                    if let captured {
                        Image(uiImage: captured).resizable().scaledToFill()
                    } else if let ghost {
                        Image(uiImage: ghost).resizable().scaledToFill().opacity(ghostOpacity)
                    }
                }
                if showGuides && !camera.accessDenied { GuidesOverlay(guides: track.guides) }
            }
            .aspectRatio(3 / 4, contentMode: .fit)
            .clipped()
            Spacer(minLength: 0)

            VStack(spacing: 20) {
                if captured == nil {
                    aids.frame(minHeight: 48)
                    shutter
                } else {
                    Text(isFirst ? "Every clip after this one lines up with it." : "Keep this one?")
                        .font(.text)
                        .frame(minHeight: 48)
                    HStack(spacing: 12) {
                        Button("Retake") { captured = nil }
                            .buttonStyle(.block(.chalk.opacity(0.18), text: .chalk))
                        Button(isSaving ? "Saving…" : "Use clip") { save() }
                            .buttonStyle(.block(.lensBlue, text: .chalk))
                    }
                    .disabled(isSaving)
                    .frame(height: 88)
                }
            }
            .padding(20)
        }
        .foregroundStyle(Color.chalk)
        .tint(.chalk)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.coal)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .task { await camera.start() }
        // Again for another track, and once the clips are there: the camera can open before them.
        .task(id: [model.clips[track.id]?.last?.id.uuidString, track.storage.rawValue]) {
            ghost = nil
            guard let last = model.clips[track.id]?.last, let frame = await model.frame(for: last, in: track) else { return }
            if !Task.isCancelled { ghost = frame }
        }
        .onDisappear { camera.stop() }
    }

    private var noAccess: some View {
        VStack(spacing: 16) {
            Text("The camera is off").font(.heading).textCase(.lowercase)
            Text("Allow it in Settings to take today’s clip.").font(.text)
            Link("Open Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                .font(.strong).underline()
        }
        .multilineTextAlignment(.center)
        .padding(24)
    }

    /// The first time there is nothing to line up with yet, so the lines need a word.
    @ViewBuilder
    private var aids: some View {
        if isFirst {
            Text("Eyes on the top line, mouth on the other.").font(.text).multilineTextAlignment(.center)
        } else {
            HStack(spacing: 12) {
                if ghost != nil {
                    Image(systemName: "square.on.square.dashed").accessibilityHidden(true)
                    Slider(value: $ghostOpacity, in: 0...0.8).accessibilityLabel("Previous clip overlay")
                } else {
                    Spacer()
                }
                Button { showGuides.toggle() } label: {
                    Image(systemName: "grid")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(showGuides ? Color.coal : .chalk)
                        .frame(width: 48, height: 48)
                        .background(showGuides ? Color.chalk : .clear)
                        .border(Color.chalk, width: 2)
                }
                .buttonStyle(.tile)
                .accessibilityLabel("Guides")
                .accessibilityAddTraits(showGuides ? .isSelected : [])
            }
        }
    }

    private var shutter: some View {
        HStack {
            Button { close() } label: {
                Group {
                    if isFirst { Text("Later").font(.strong) } else { Image(systemName: "xmark").font(.system(size: 22, weight: .bold)) }
                }
                .frame(width: 72, height: 72)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(isFirst ? "Later" : "Close")
            .disabled(isSaving)
            Spacer()
            Button { Task { await filmClip() } } label: { Lens().frame(width: 88) }
                .buttonStyle(.tile)
                .disabled(!camera.isAuthorized || camera.isCapturing)
                .opacity(camera.isAuthorized ? 1 : 0.35)
                .accessibilityLabel("Take clip")
            Spacer()
            Button { camera.flip() } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera.fill").font(.system(size: 24))
                    .frame(width: 72, height: 72)
                    .contentShape(Rectangle())
            }
            .disabled(!camera.isAuthorized)
            .accessibilityLabel("Switch camera")
        }
    }

    private func filmClip() async {
        captured = await camera.capture().flatMap(UIImage.init(data:))
        clipID = UUID()
    }

    private func close() {
        camera.stop() // Before its preview goes, for the same reason.
        guard let onFirstClip else { return dismiss() }
        isSaving = true
        Task { await onFirstClip(nil, true) }
    }

    private func save() {
        guard let captured else { return }
        camera.stop()
        isSaving = true
        Task {
            if let onFirstClip {
                await onFirstClip(captured, camera.position == .front)
            } else {
                // On the phone, that is: it goes up after this.
                let isSaved = await model.capture(captured, for: track, source: .camera, id: clipID)
                isSaving = false
                // Closing would lose the only copy. The reason is on screen by now...
                if isSaved { dismiss() } else { await camera.start() }
            }
        }
    }
}
