import AndEncoreKit
import AVFoundation
import SwiftUI

/// The film of a track. It starts by itself: whoever taps play wants to see it play.
struct PlayerView: View {
    let track: Track
    @Environment(AppModel.self) private var model

    @State private var options = Film.Options()
    @State private var showsDates = true
    @State private var film: Film?
    @State private var player = AVPlayer()
    @State private var position = 0.0
    @State private var isPlaying = false
    @State private var isScrubbing = false
    /// Clips still on their way from the track's storage.
    @State private var fetching: (done: Int, total: Int)?
    @State private var missing = 0
    @State private var video: URL?
    @State private var videoProgress: Double?

    private var all: [Clip] { model.clips[track.id] ?? [] }
    private var clips: [Clip] { Playback.film(all, mode: options.mode) }
    private var hasSeveralPerDay: Bool { Playback.dayCount(all) < all.count }
    private var canvas: FilmCanvas { film?.canvas ?? FilmCanvas(options.shape, for: clips) }

    var body: some View {
        VStack(spacing: 16) {
            screen
            controls
            BlockPicker("Speed", selection: $options.isFast, [(false, "As filmed"), (true, "1 second each")])
            if hasSeveralPerDay {
                BlockPicker("Clips", selection: $options.mode, [(.everyClip, "Every clip"), (.onePerDay, "One per day")])
            }
            share
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.paper)
        .navigationTitle(track.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { menu }
        .task(id: Wanted(clips: clips.map(\.id), options: options)) { await build() }
        .task { await follow() }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { note in
            guard note.object as? AVPlayerItem === player.currentItem else { return }
            isPlaying = false
        }
        .onChange(of: showsDates) { video = nil }
        .onDisappear {
            player.pause()
            Sound.set(.quiet)
        }
    }

    private var screen: some View {
        ZStack(alignment: .bottomLeading) {
            Color.coal
            PlayerScreen(player: player)
                .onTapGesture { toggle() }
                .accessibilityHidden(true)
            if let fetching {
                ProgressView(value: Double(fetching.done), total: Double(max(fetching.total, 1))) {
                    Text("Getting clip \(min(fetching.done + 1, fetching.total)) of \(fetching.total)…").foregroundStyle(Color.chalk)
                }
                .tint(.playYellow)
                .padding(24)
                .frame(maxHeight: .infinity)
            } else if showsDates, let clip = film?.scene(at: position)?.clip {
                Text(label(for: clip))
                    .font(.small)
                    .foregroundStyle(Color.chalk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.coal)
                    .padding(.bottom, 16)
            }
        }
        .aspectRatio(canvas.width / canvas.height, contentMode: .fit)
        .frame(maxHeight: .infinity)
    }

    private var controls: some View {
        HStack(spacing: 16) {
            Button(action: toggle) {
                Color.playYellow
                    .overlay {
                        if isPlaying {
                            HStack(spacing: 7) {
                                Rectangle().frame(width: 8)
                                Rectangle().frame(width: 8)
                            }
                            .padding(.vertical, 18)
                        } else {
                            Triangle().padding(.vertical, 17).padding(.leading, 20).padding(.trailing, 16)
                        }
                    }
                    .foregroundStyle(Color.coal)
                    .frame(width: 60, height: 60)
            }
            .buttonStyle(.tile)
            .accessibilityLabel(isPlaying ? "Pause" : "Play")
            .disabled(film == nil)
            Slider(value: Binding(get: { position }, set: seek), in: 0...max(film?.duration ?? 1, 0.1)) { isScrubbing = $0 }
                .tint(.ink)
                .disabled(film == nil)
                .accessibilityLabel("Position")
            Text(Self.length(film?.duration ?? 0)).font(.small).monospacedDigit()
        }
    }

    @ViewBuilder
    private var share: some View {
        if missing > 0 {
            Text("^[\(missing) clip](inflect: true) couldn’t be loaded. The film goes on without.").font(.small)
        }
        if let videoProgress {
            ProgressView(value: videoProgress) { Text("Making the video… Keep the app open.") }
                .tint(.frameRed)
                .frame(minHeight: 56)
        } else if let video {
            ShareLink("Share video", item: video).buttonStyle(.block(.lensBlue, text: .chalk))
        } else {
            Button("Make a video") { makeVideo() }
                .buttonStyle(.block)
                .disabled(film == nil)
        }
    }

    private var menu: some View {
        Menu("Options", systemImage: "slider.horizontal.3") {
            Picker("Shape", selection: $options.shape) {
                Text("As most clips").tag(FilmCanvas.Shape.asFilmed)
                Text("Upright (9:16)").tag(FilmCanvas.Shape.upright)
                Text("Wide (16:9)").tag(FilmCanvas.Shape.wide)
                Text("Square").tag(FilmCanvas.Shape.square)
            }
            Toggle("Fill the frame", isOn: $options.fills)
            Toggle("Sound", isOn: $options.hasSound)
            Toggle("Show dates", isOn: $showsDates)
        }
        .disabled(videoProgress != nil)
    }

    private func label(for clip: Clip) -> String {
        guard hasSeveralPerDay, options.mode == .everyClip else { return clip.filmedOn.text }
        return "\(clip.filmedOn.text), \(clip.capturedAt.formatted(date: .omitted, time: .shortened))"
    }

    private static func length(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded()).formatted(.time(pattern: .minuteSecond))
    }

    // MARK: Playing

    private func toggle() {
        guard let film else { return }
        if isPlaying {
            player.pause()
        } else {
            if position >= film.duration - 0.1 { seek(0) }
            player.play()
        }
        isPlaying.toggle()
    }

    private func seek(_ seconds: Double) {
        position = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func follow() async {
        while !Task.isCancelled {
            if isPlaying, !isScrubbing { position = player.currentTime().seconds }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Again after every change. The clips are on the phone by then, so that takes a moment.
    private func build() async {
        let (clips, options) = (self.clips, self.options)
        video = nil
        player.pause()
        let videos = await fetch(clips)
        guard !Task.isCancelled else { return }
        fetching = nil
        missing = clips.count - videos.count
        let new = await Film(videos, options: options)
        guard !Task.isCancelled else { return }
        film = new
        guard let new else { return player.replaceCurrentItem(with: nil) }
        Sound.set(options.hasSound ? .film : .quiet)
        player.replaceCurrentItem(with: new.playerItem())
        seek(0)
        player.play()
        isPlaying = true
    }

    /// A few at a time: on a new phone, none of them is here yet.
    private func fetch(_ clips: [Clip]) async -> [(clip: Clip, video: URL)] {
        var found: [UUID: URL] = [:]
        var left = clips[...]
        let start = Date()
        while !left.isEmpty, !Task.isCancelled {
            let batch = left.prefix(6)
            left = left.dropFirst(6)
            await withTaskGroup(of: (UUID, URL?).self) { group in
                for clip in batch {
                    group.addTask { @MainActor in (clip.id, await model.playable(clip, in: track)) }
                }
                for await (id, url) in group { found[id] = url }
            }
            // Not for the blink it takes when all are here...
            if Date().timeIntervalSince(start) > 0.5 { fetching = (clips.count - left.count, clips.count) }
        }
        return clips.compactMap { clip in found[clip.id].map { (clip, $0) } }
    }

    /// Works on the film of the moment it starts: that can change before it ends.
    private func makeVideo() {
        guard let film else { return }
        let (options, dates) = (self.options, showsDates)
        player.pause()
        isPlaying = false
        videoProgress = 0
        Task {
            let made = await model.run {
                try await ScreenAwake.during { try await film.export(dates: dates) { videoProgress = $0 } }
            }
            videoProgress = nil
            if options == self.options, dates == showsDates, film.scenes.map(\.clip.id) == self.film?.scenes.map(\.clip.id) { video = made }
        }
    }
}

private struct Wanted: Equatable {
    let clips: [UUID]
    let options: Film.Options
}
