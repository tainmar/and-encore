import AndEncoreKit
@preconcurrency import AVFoundation
import UIKit

/// A video file: how long and how big it is, pieces of it, and pictures from it.
struct Footage: Sendable {
    let url: URL
    /// Seconds of picture. The sound can be a little longer or shorter.
    let duration: Double
    /// As it plays, so after any turn the file asks for.
    let size: CGSize

    /// Fails on anything that isn't a video.
    init(_ url: URL) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw FootageError.notAVideo }
        let (natural, transform, range) = try await track.load(.naturalSize, .preferredTransform, .timeRange)
        let shown = CGRect(origin: .zero, size: natural).applying(transform)
        self.url = url
        duration = range.duration.seconds
        size = CGSize(width: shown.width.rounded(), height: shown.height.rounded())
        guard duration.isFinite, duration > 0, size.width > 0, size.height > 0 else { throw FootageError.notAVideo }
    }

    var shape: ClipShape {
        ClipShape(durationMs: Int((duration * 1000).rounded()), width: Int(size.width), height: Int(size.height))
    }

    var isClip: Bool { ClipLength.isFine(shape.durationMs) }

    /// A piece of it as a new file, at most 1920 pixels long, without the place it was filmed. Nil for all of it.
    /// It is encoded again: copied as it is, a piece could only start at a key frame, which may be seconds away.
    func cut(_ cut: Cut?) async throws -> Footage {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let small = AVAssetExportPresetHEVC1920x1080
        let preset = await AVAssetExportSession.compatibility(ofExportPreset: small, with: asset, outputFileType: .mp4)
            ? small : AVAssetExportPreset1920x1080
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { throw FootageError.cannotBeCut }
        let target = Self.temporaryFile("mp4")
        session.outputURL = target
        session.outputFileType = .mp4
        session.metadataItemFilter = .forSharing()
        session.shouldOptimizeForNetworkUse = true
        if let cut {
            session.timeRange = CMTimeRange(
                start: CMTime(seconds: cut.start, preferredTimescale: 600), duration: CMTime(seconds: cut.length, preferredTimescale: 600)
            )
        }
        await session.export()
        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: target)
            throw session.error ?? FootageError.cannotBeCut
        }
        return try await Footage(target)
    }

    // MARK: Pictures

    /// The picture nearest to `second`, no longer than `longest` pixels on any side.
    func picture(at second: Double, longest: CGFloat) async throws -> UIImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: longest, height: longest)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 5)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 5)
        let time = CMTime(seconds: min(max(0, second), lastPicture), preferredTimescale: 600)
        return UIImage(cgImage: try await generator.image(at: time).image)
    }

    /// Asking for the very end finds nothing.
    var lastPicture: Double { max(0, duration - 0.05) }

    /// Beginning, middle and end side by side, as JPEG: what an agent sees of a clip.
    func strip() async throws -> Data {
        var pictures: [UIImage] = []
        for second in [0, duration / 2, lastPicture] { pictures.append(try await picture(at: second, longest: 512)) }
        let each = pictures[0].size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let canvas = CGSize(width: each.width * CGFloat(pictures.count), height: each.height)
        return UIGraphicsImageRenderer(size: canvas, format: format).jpegData(withCompressionQuality: 0.8) { _ in
            for (index, picture) in pictures.enumerated() {
                picture.draw(in: CGRect(origin: CGPoint(x: each.width * CGFloat(index), y: 0), size: each))
            }
        }
    }

    static func temporaryFile(_ fileExtension: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(fileExtension)")
    }

    /// AVFoundation goes by the extension, and the server's links have none.
    static func temporaryFile(with video: Data) throws -> URL {
        let file = temporaryFile(ClipFormat(of: video.prefix(16)).fileExtension)
        try video.write(to: file)
        return file
    }
}

enum FootageError: LocalizedError {
    case notAVideo, cannotBeCut, wrongLength

    var errorDescription: String? {
        switch self {
        case .notAVideo: "That file isn't a video & encore can open."
        case .cannotBeCut: "The clip couldn't be cut from the video. Keep the app open and try again."
        case .wrongLength: "A clip lasts 1 to 2 seconds. That one came out at another length, so it wasn't kept."
        }
    }
}
