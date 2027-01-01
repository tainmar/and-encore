import AndEncoreKit
import AVFoundation
import SwiftUI

/// Finds the moment in a longer video: a window of a clip's length that plays over and over while it moves.
/// One video can give several clips.
struct CutView: View {
    let videos: [LongVideo]
    let track: Track
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var index = 0
    @State private var cut: Cut?
    @State private var player = AVPlayer()
    @State private var pictures: [UIImage] = []
    @State private var added = 0
    @State private var isBusy = false
    @State private var isDragging = false

    private var video: LongVideo { videos[index] }
    private var duration: Double { video.footage.duration }
    private var length: Double { Double(track.clipMs) / 1000 }
    private var isLast: Bool { index == videos.count - 1 }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                PlayerScreen(player: player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.coal)
                    .accessibilityHidden(true)
                Text(caption).font(.small).multilineTextAlignment(.center)
                filmstrip.frame(height: 64)
                HStack(spacing: 12) {
                    nudge(-0.5, "chevron.left", "Half a second earlier")
                    Button(isBusy ? "Adding…" : "Add this moment", action: add)
                        .buttonStyle(.block(.frameRed, text: .chalk))
                    nudge(0.5, "chevron.right", "Half a second later")
                }
                if videos.count - index > 1 {
                    PlainButton("Take the middle of all \(videos.count - index)", action: addTheRest)
                }
            }
            .disabled(isBusy)
            .padding(16)
            .foregroundStyle(Color.ink)
            .background(Color.paper)
            .navigationTitle(videos.count > 1 ? "Video \(index + 1) of \(videos.count)" : "Pick a moment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(isLast ? "Done" : added > 0 ? "Next" : "Skip", action: next).disabled(isBusy)
                }
            }
        }
        .interactiveDismissDisabled()
        .task(id: video.id) { await open() }
        .task { await loop() }
        .onDisappear {
            player.pause()
            Sound.set(.quiet)
            for each in videos { try? FileManager.default.removeItem(at: each.footage.url) }
        }
    }

    private var caption: LocalizedStringKey {
        added == 0
            ? "\(video.filmedAt.formatted(date: .abbreviated, time: .shortened)). Drag to the moment you want."
            : "^[\(added) moment](inflect: true) added. Drag to another, or go on."
    }

    private var filmstrip: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let window = max(28, width * length / duration)
            let start = cut?.start ?? 0
            let x = (width - window) * (duration > length ? start / (duration - length) : 0)
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(pictures.indices, id: \.self) { place in
                        Color.clear
                            .overlay { Image(uiImage: pictures[place]).resizable().scaledToFill() }
                            .clipped()
                    }
                }
                .overlay { Color.coal.opacity(0.35) }
                .background(Color.ink.opacity(0.12))
                Rectangle().strokeBorder(Color.frameRed, lineWidth: 5)
                    .background(Color.chalk.opacity(0.25))
                    .frame(width: window)
                    .offset(x: x)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        isDragging = true
                        move(to: (drag.location.x - window / 2) / max(1, width - window) * (duration - length))
                    }
                    .onEnded { _ in isDragging = false }
            )
        }
        .accessibilityElement()
        .accessibilityLabel("Moment")
        .accessibilityValue("\(Duration.seconds(cut?.start ?? 0).formatted(.time(pattern: .minuteSecond)))")
        .accessibilityAdjustableAction { direction in move(to: (cut?.start ?? 0) + (direction == .increment ? 0.5 : -0.5)) }
    }

    /// In a long video, a finger on the strip is too coarse.
    private func nudge(_ seconds: Double, _ symbol: String, _ label: LocalizedStringKey) -> some View {
        Button { move(to: (cut?.start ?? 0) + seconds) } label: {
            Image(systemName: symbol).font(.system(size: 18, weight: .bold))
                .frame(width: 56, height: 56)
                .overlay { Rectangle().strokeBorder(Color.ink, lineWidth: 2) }
        }
        .buttonStyle(.tile)
        .accessibilityLabel(label)
    }

    private func move(to start: Double) {
        guard let moved = cut?.moved(to: start, in: duration), moved != cut else { return }
        cut = moved
        rewind()
    }

    private func rewind() {
        let slack = CMTime(value: 1, timescale: 30)
        player.seek(to: CMTime(seconds: cut?.start ?? 0, preferredTimescale: 600), toleranceBefore: slack, toleranceAfter: slack)
    }

    private func open() async {
        cut = Cut.middle(of: duration, length: length)
        pictures = []
        added = 0
        Sound.set(.film)
        player.replaceCurrentItem(with: AVPlayerItem(url: video.footage.url))
        rewind()
        player.play()
        var found: [UIImage] = []
        for place in 0..<8 {
            guard let picture = try? await video.footage.picture(at: duration * (Double(place) + 0.5) / 8, longest: 200) else { continue }
            if Task.isCancelled { return }
            found.append(picture)
        }
        pictures = found
    }

    private func loop() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(30))
            guard let cut, !isBusy else { continue }
            if isDragging { player.pause() } else if player.rate == 0 { player.play() }
            if player.currentTime().seconds >= cut.end - 0.02 { rewind() }
        }
    }

    private func add() {
        guard let cut else { return }
        isBusy = true
        player.pause()
        Task {
            if await LibraryImporter.add(cut, of: video.footage, capturedAt: video.filmedAt.addingTimeInterval(cut.start), to: track, model: model) {
                added += 1
            } else if model.lastError == nil {
                model.lastError = FootageError.cannotBeCut.localizedDescription
            }
            isBusy = false
        }
    }

    private func next() {
        if isLast { dismiss() } else { index += 1 }
    }

    private func addTheRest() {
        isBusy = true
        player.pause()
        Task {
            var failed = 0
            await ScreenAwake.during {
                for each in videos[index...] {
                    let middle = Cut.middle(of: each.footage.duration, length: length)
                    if !(await LibraryImporter.add(middle, of: each.footage, capturedAt: each.filmedAt.addingTimeInterval(middle.start), to: track, model: model)) { failed += 1 }
                }
            }
            if failed > 0 { model.lastError = failed == 1 ? "1 video couldn't be cut." : "\(failed) videos couldn't be cut." }
            dismiss()
        }
    }
}
