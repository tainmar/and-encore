import AndEncoreKit
import AVFoundation
import SwiftUI

/// One tap films for as long as the track's clips last, and stops by itself. The last moment of the clip before
/// can show through, for those who want one clip to run into the next.
struct CaptureView: View {
    private let opened: Track
    /// The first clip is filmed before there is a track to put it in, so it goes here instead: with nil
    /// for "later", and whether it is a selfie.
    var onFirstClip: (@MainActor (URL?, Bool) async -> Void)?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @StateObject private var camera = CameraController()

    @State private var showsLast = false
    @State private var last: UIImage?
    @State private var filmed: URL?
    /// Of the clip just filmed, so that saving it twice doesn't add it twice.
    @State private var clipID = UUID()
    @State private var hasFailed = false
    @State private var isSaving = false

    init(track: Track, onFirstClip: (@MainActor (URL?, Bool) async -> Void)? = nil) {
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
                    .disabled(isSaving || camera.isBusy)
                    .padding(.vertical, 12)
            }
            Spacer(minLength: 0)
            ZStack {
                if camera.accessDenied {
                    noAccess
                } else {
                    // Stays under the clip just filmed: removing the preview of a running camera sets the
                    // camera up again on the main thread, and nothing is drawn until that is done.
                    CameraPreview(camera: camera)
                    if let filmed {
                        Color.coal
                        LoopingVideo(url: filmed, isMuted: false)
                    } else if let last, showsLast {
                        Image(uiImage: last).resizable().scaledToFill().opacity(0.4).allowsHitTesting(false)
                    }
                }
            }
            .aspectRatio(9 / 16, contentMode: .fit)
            .clipped()
            Spacer(minLength: 0)

            VStack(spacing: 12) {
                if filmed == nil {
                    hint.frame(minHeight: 48)
                    shutter
                } else {
                    Text("Keep this one?").font(.text).frame(minHeight: 48)
                    HStack(spacing: 12) {
                        Button("Retake", action: discard)
                            .buttonStyle(.block(.chalk.opacity(0.18), text: .chalk))
                        Button(isSaving ? "Saving…" : "Use clip") { save() }
                            .buttonStyle(.block(.lensBlue, text: .chalk))
                    }
                    .disabled(isSaving)
                    .frame(height: 92)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .foregroundStyle(Color.chalk)
        .tint(.chalk)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.coal)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .task { await camera.start() }
        // Again for another track, and once the clips are there: the camera can open before them.
        .task(id: [model.clips[track.id]?.last?.id.uuidString, showsLast.description]) {
            last = nil
            guard showsLast, let clip = model.clips[track.id]?.last, let frame = await model.lastFrame(of: clip, in: track) else { return }
            if !Task.isCancelled { last = frame }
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

    private var hint: some View {
        HStack(spacing: 12) {
            Text(message).font(.text).frame(maxWidth: .infinity, alignment: isFirst ? .center : .leading)
                .multilineTextAlignment(isFirst ? .center : .leading)
            if !isFirst, model.clips[track.id]?.isEmpty == false {
                Button { showsLast.toggle() } label: {
                    Image(systemName: "square.on.square.dashed")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(showsLast ? Color.coal : .chalk)
                        .frame(width: 48, height: 48)
                        .background(showsLast ? Color.chalk : .clear)
                        .border(Color.chalk, width: 2)
                }
                .buttonStyle(.tile)
                .accessibilityLabel("Show the end of the last clip")
                .accessibilityAddTraits(showsLast ? .isSelected : [])
            }
        }
    }

    private var message: LocalizedStringKey {
        if hasFailed { return "That didn’t work. Try again." }
        if showsLast { return "Start where the last one ended." }
        return "Tap once. It stops after \(Self.seconds(track.clipMs)) s."
    }

    static func seconds(_ milliseconds: Int) -> String {
        (Double(milliseconds) / 1000).formatted(.number.precision(.fractionLength(0...1)))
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
            .disabled(isSaving || camera.isBusy)
            Spacer()
            Shutter(camera: camera, milliseconds: track.clipMs) { Task { await film() } }
            Spacer()
            Button { camera.flip() } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera.fill").font(.system(size: 24))
                    .frame(width: 72, height: 72)
                    .contentShape(Rectangle())
            }
            .disabled(!camera.isAuthorized || camera.isBusy)
            .accessibilityLabel("Switch camera")
        }
    }

    private func film() async {
        let clip = await camera.film(milliseconds: track.clipMs)
        hasFailed = clip == nil
        filmed = clip
        clipID = UUID()
    }

    private func discard() {
        if let filmed { try? FileManager.default.removeItem(at: filmed) }
        filmed = nil
    }

    private func close() {
        camera.stop() // Before its preview goes, for the same reason.
        guard let onFirstClip else { return dismiss() }
        isSaving = true
        Task { await onFirstClip(nil, true) }
    }

    private func save() {
        guard let filmed else { return }
        camera.stop()
        isSaving = true
        Task {
            if let onFirstClip {
                await onFirstClip(filmed, camera.position == .front)
                discard()
            } else {
                // On the phone, that is: it goes up after this.
                let isSaved = await model.capture(filmed, for: track, source: .camera, id: clipID)
                isSaving = false
                // Closing would lose the only copy. The reason is on screen by now...
                guard isSaved else { return await camera.start() }
                dismiss()
                discard()
            }
        }
    }
}
