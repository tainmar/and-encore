import AndEncoreKit
@preconcurrency import AVFoundation
import UIKit

/// A track's clips one after the other, as one thing that plays, scrubs and turns into a file.
struct Film: @unchecked Sendable {
    struct Options: Equatable, Sendable {
        var mode = PlaybackMode.everyClip
        /// Only the middle second of each clip.
        var isFast = false
        var shape = FilmCanvas.Shape.asFilmed
        /// Clips of another shape fill the frame, with their edges cut off.
        var fills = false
        var hasSound = true
    }

    struct Scene: Sendable {
        let clip: Clip
        let start: CMTime
        let end: CMTime
    }

    let scenes: [Scene]
    let canvas: FilmCanvas
    private let composition: AVComposition
    private let pictures: AVVideoComposition
    private let sound: AVAudioMix

    var duration: Double { composition.duration.seconds }

    /// Clips that can't be opened are left out. Nil when that leaves none.
    init?(_ clips: [(clip: Clip, video: URL)], options: Options) async {
        let composition = AVMutableComposition()
        guard let picture = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        let sound = options.hasSound ? composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) : nil
        let canvas = FilmCanvas(options.shape, for: clips.map(\.clip))
        let volume = AVMutableAudioMixInputParameters(track: sound)
        var (scenes, instructions, hasAnySound) = ([Scene](), [AVMutableVideoCompositionInstruction](), false)
        var now = CMTime.zero

        for (clip, url) in clips {
            if Task.isCancelled { return nil }
            let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let source = try? await asset.loadTracks(withMediaType: .video).first,
                  let (size, turn, whole) = try? await source.load(.naturalSize, .preferredTransform, .timeRange)
            else { continue }
            let range = options.isFast ? Self.middleSecond(of: whole) : whole
            guard range.duration > .zero, (try? picture.insertTimeRange(range, of: source, at: now)) != nil else { continue }

            if let sound, let heard = try? await asset.loadTracks(withMediaType: .audio).first,
               let recorded = try? await heard.load(.timeRange) {
                // Sound starts and ends a little apart from the picture...
                let common = range.intersection(recorded)
                let start = now + (common.start - range.start)
                if common.duration > .zero, (try? sound.insertTimeRange(common, of: heard, at: start)) != nil {
                    hasAnySound = true
                    // Cut straight, every change of clip would click...
                    let fade = CMTime(value: 1, timescale: 50)
                    let end = start + common.duration
                    volume.setVolumeRamp(fromStartVolume: 0, toEndVolume: 1, timeRange: CMTimeRange(start: start, duration: fade))
                    volume.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0, timeRange: CMTimeRange(start: end - fade, duration: fade))
                }
            }

            let end = now + range.duration
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: picture)
            layer.setTransform(Self.transform(size: size, turn: turn, canvas: canvas, fills: options.fills), at: now)
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: now, end: end)
            instruction.layerInstructions = [layer]
            instruction.backgroundColor = UIColor(white: 0.08, alpha: 1).cgColor
            instructions.append(instruction)
            scenes.append(Scene(clip: clip, start: now, end: end))
            now = end
        }
        guard !scenes.isEmpty else { return nil }
        // An empty track makes the film fail to play...
        if let sound, !hasAnySound { composition.removeTrack(sound) }

        let pictures = AVMutableVideoComposition()
        pictures.instructions = instructions
        pictures.renderSize = CGSize(width: canvas.width, height: canvas.height)
        pictures.frameDuration = CMTime(value: 1, timescale: 30)
        // HDR clips next to ordinary ones would jump in brightness...
        pictures.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        pictures.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        pictures.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        let mix = AVMutableAudioMix()
        if hasAnySound { mix.inputParameters = [volume] }

        self.scenes = scenes
        self.canvas = canvas
        self.composition = composition
        self.pictures = pictures
        self.sound = mix
    }

    private static func middleSecond(of range: CMTimeRange) -> CMTimeRange {
        let cut = Cut.middle(of: range.duration.seconds, length: 1)
        return CMTimeRange(
            start: range.start + CMTime(seconds: cut.start, preferredTimescale: 600),
            duration: min(CMTime(seconds: cut.length, preferredTimescale: 600), range.duration)
        )
    }

    /// Upright first, as its file asks, and then into its place on the canvas.
    private static func transform(size: CGSize, turn: CGAffineTransform, canvas: FilmCanvas, fills: Bool) -> CGAffineTransform {
        let shown = CGRect(origin: .zero, size: size).applying(turn)
        let place = canvas.place(width: shown.width, height: shown.height, fills: fills)
        return turn
            .concatenating(CGAffineTransform(translationX: -shown.minX, y: -shown.minY))
            .concatenating(CGAffineTransform(scaleX: place.scale, y: place.scale))
            .concatenating(CGAffineTransform(translationX: place.x, y: place.y))
    }

    /// The last one whose start has passed.
    func scene(at seconds: Double) -> Scene? {
        scenes.last { $0.start.seconds <= seconds + 0.001 } ?? scenes.first
    }

    @MainActor
    func playerItem() -> AVPlayerItem {
        let item = AVPlayerItem(asset: composition)
        item.videoComposition = pictures
        item.audioMix = sound
        return item
    }

    // MARK: A file to share

    /// With `dates`, the day stands in the corner of each clip.
    @MainActor
    func export(dates: Bool, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw FilmError.notMade
        }
        // In a folder of its own, because people see its name when they share it...
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("film-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("& encore.mp4")
        session.outputURL = file
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        session.videoComposition = dates ? withDates() : pictures
        session.audioMix = sound

        let watch = Task { @MainActor in
            while !Task.isCancelled {
                progress(Double(session.progress))
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { watch.cancel() }
        await withTaskCancellationHandler { await session.export() } onCancel: { session.cancelExport() }
        switch session.status {
        case .completed: return file
        case .cancelled: throw CancellationError()
        default: throw FilmError.notMade
        }
    }

    /// Core Animation draws the dates into the file. A player refuses a composition that has this.
    @MainActor
    private func withDates() -> AVVideoComposition {
        guard let copy = pictures.mutableCopy() as? AVMutableVideoComposition else { return pictures }
        let size = copy.renderSize
        let (whole, video, caption) = (CALayer(), CALayer(), CALayer())
        whole.frame = CGRect(origin: .zero, size: size)
        video.frame = whole.frame
        // Counted from the bottom here. All captions are equally wide, so none gets stretched.
        let strip = CGSize(width: size.width, height: 96)
        caption.frame = CGRect(x: 0, y: size.height * 0.05, width: strip.width, height: strip.height)

        var drawn: [Day: CGImage] = [:]
        for day in Set(scenes.map(\.clip.filmedOn)) { drawn[day] = Self.caption(day.text, size: strip) }
        let change = CAKeyframeAnimation(keyPath: "contents")
        change.calculationMode = .discrete
        change.values = scenes.compactMap { drawn[$0.clip.filmedOn] }
        change.keyTimes = scenes.map { NSNumber(value: $0.start.seconds / duration) } + [1]
        change.duration = duration
        change.beginTime = AVCoreAnimationBeginTimeAtZero
        change.isRemovedOnCompletion = false
        change.fillMode = .both
        caption.add(change, forKey: "dates")

        whole.addSublayer(video)
        whole.addSublayer(caption)
        copy.animationTool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: video, in: whole)
        return copy
    }

    private static func caption(_ text: String, size: CGSize) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let font = UIFont(name: "Futura-Bold", size: 44) ?? .boldSystemFont(ofSize: 44)
            let words = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: UIColor(red: 0.965, green: 0.957, blue: 0.937, alpha: 1)])
            let needed = words.size()
            UIColor(white: 0.08, alpha: 1).setFill()
            context.fill(CGRect(x: 48, y: 0, width: needed.width + 48, height: size.height))
            words.draw(at: CGPoint(x: 72, y: (size.height - needed.height) / 2))
        }.cgImage
    }
}

enum FilmError: LocalizedError {
    case notMade
    var errorDescription: String? { "The film couldn't be made. Keep the app open and try again." }
}
