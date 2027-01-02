import AndEncoreKit
@preconcurrency import AVFoundation
import CoreImage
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
        /// From the clip's own picture to its place on the canvas, counted from the top left.
        fileprivate let placing: CGAffineTransform
    }

    let scenes: [Scene]
    let canvas: FilmCanvas
    private let composition: AVComposition
    private let pictures: AVVideoComposition
    private let pictureTrack: CMPersistentTrackID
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
            let placing = Self.transform(size: size, turn: turn, canvas: canvas, fills: options.fills)
            layer.setTransform(placing, at: now)
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: now, end: end)
            instruction.layerInstructions = [layer]
            instruction.backgroundColor = UIColor(white: 0.08, alpha: 1).cgColor
            instructions.append(instruction)
            scenes.append(Scene(clip: clip, start: now, end: end, placing: placing))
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
        pictureTrack = picture.trackID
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

    /// Drawn by our own compositor: Core Animation's tool for this crashes in the simulator, so no test could see it.
    @MainActor
    private func withDates() -> AVVideoComposition {
        guard let copy = pictures.mutableCopy() as? AVMutableVideoComposition else { return pictures }
        let strip = CGSize(width: copy.renderSize.width, height: 96)
        var drawn: [Day: CIImage] = [:]
        for day in Set(scenes.map(\.clip.filmedOn)) {
            // Counted from the bottom here.
            drawn[day] = Self.caption(day.text, size: strip).map {
                CIImage(cgImage: $0).transformed(by: CGAffineTransform(translationX: 0, y: (copy.renderSize.height * 0.05).rounded()))
            }
        }
        copy.customVideoCompositorClass = DatedCompositor.self
        copy.instructions = scenes.map {
            DatedInstruction(
                timeRange: CMTimeRange(start: $0.start, end: $0.end), track: pictureTrack,
                placing: $0.placing, caption: drawn[$0.clip.filmedOn]
            )
        }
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

private final class DatedInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let track: CMPersistentTrackID
    let placing: CGAffineTransform
    let caption: CIImage?

    init(timeRange: CMTimeRange, track: CMPersistentTrackID, placing: CGAffineTransform, caption: CIImage?) {
        self.timeRange = timeRange
        self.track = track
        self.placing = placing
        self.caption = caption
        requiredSourceTrackIDs = [NSNumber(value: track)]
    }
}

/// Puts a clip in its place, and its day on top.
private final class DatedCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ]
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colors = CGColorSpace(name: CGColorSpace.itur_709)

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? DatedInstruction,
              let frame = request.sourceFrame(byTrackID: instruction.track),
              let output = request.renderContext.newPixelBuffer()
        else { return request.finish(with: FilmError.notMade) }

        let canvas = CGRect(origin: .zero, size: request.renderContext.size)
        let source = CIImage(cvPixelBuffer: frame)
        // Core Image counts from the bottom, and the transform from the top.
        func flip(_ height: CGFloat) -> CGAffineTransform { CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height) }
        let placed = source.transformed(by: flip(source.extent.height).concatenating(instruction.placing).concatenating(flip(canvas.height)))
        var picture = placed.composited(over: CIImage(color: CIColor(red: 0.08, green: 0.08, blue: 0.08)))
        if let caption = instruction.caption { picture = caption.composited(over: picture) }
        context.render(picture.cropped(to: canvas), to: output, bounds: canvas, colorSpace: colors)
        request.finish(withComposedVideoFrame: output)
    }
}
