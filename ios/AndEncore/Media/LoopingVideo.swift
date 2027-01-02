import AVFoundation
import SwiftUI
import UIKit

/// A clip that plays over and over. Still for people who turned motion off.
struct LoopingVideo: UIViewRepresentable {
    let url: URL
    var isMuted = true
    var isPlaying = true
    /// Fills the space, with its edges cut off.
    var fills = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> LoopView { LoopView() }

    func updateUIView(_ view: LoopView, context: Context) {
        view.playerLayer.videoGravity = fills ? .resizeAspectFill : .resizeAspect
        view.show(url, isMuted: isMuted, isPlaying: isPlaying && !reduceMotion)
    }

    static func dismantleUIView(_ view: LoopView, coordinator: ()) { view.stop() }

    final class LoopView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

        private let player = AVQueuePlayer()
        private var looper: AVPlayerLooper?
        private var url: URL?
        private var isPlaying = false

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            playerLayer.player = player
            player.preventsDisplaySleepDuringVideoPlayback = false
            // iOS pauses it when the app leaves the screen, and doesn't start it again...
            NotificationCenter.default.addObserver(self, selector: #selector(resume), name: UIApplication.didBecomeActiveNotification, object: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        func show(_ url: URL, isMuted: Bool, isPlaying: Bool) {
            if url != self.url {
                self.url = url
                looper?.disableLooping()
                player.removeAllItems()
                looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
            }
            player.isMuted = isMuted
            self.isPlaying = isPlaying
            if isPlaying { player.play() } else { player.pause() }
        }

        func stop() {
            isPlaying = false
            looper?.disableLooping()
            player.pause()
            player.removeAllItems()
        }

        @objc private func resume() { if isPlaying { player.play() } }
    }
}

/// An `AVPlayer` on screen, without controls.
struct PlayerScreen: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> ScreenView {
        let view = ScreenView()
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: ScreenView, context: Context) {}

    final class ScreenView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
