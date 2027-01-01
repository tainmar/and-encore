import ImageIO
import UIKit

/// Playback-resolution copies of every frame, kept on device whatever the track's durable storage.
/// Playing 3,000 frames straight from ClipKit, CloudKit or Drive would be unwatchable.
actor LocalCache {
    static let shared = LocalCache()
    private static let maxDimension: CGFloat = 1440

    private let root = URL.applicationSupportDirectory.appending(path: "frames")

    /// Keyed by clip ID: a day can hold any number of clips.
    private func url(clip: UUID, track: UUID) -> URL {
        root.appending(path: track.uuidString).appending(path: "\(clip.uuidString).jpg")
    }

    /// Fails on anything that isn't a picture.
    func store(_ data: Data, clip: UUID, track: UUID) throws {
        guard let jpeg = UIImage(data: data).flatMap({ Self.downsize($0).jpegData(compressionQuality: 0.85) }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let target = url(clip: clip, track: track)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jpeg.write(to: target, options: .atomic)
    }

    func image(clip: UUID, track: UUID) -> UIImage? {
        UIImage(contentsOfFile: url(clip: clip, track: track).path)
    }

    /// A grid shows hundreds at once: decoded at playback size, they would exhaust the memory.
    func thumbnail(clip: UUID, track: UUID) -> UIImage? {
        CGImageSourceCreateWithURL(url(clip: clip, track: track) as CFURL, nil).flatMap { Self.decode($0, maxDimension: 400) }
    }

    /// An original, ready to draw. The limit is above what an iPhone's 12-megapixel clip has: a 48-megapixel
    /// one from the library would take 200 MB of memory.
    static func decode(_ original: Data?) async -> UIImage? {
        original.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap { decode($0, maxDimension: 4096) }
    }

    private static func decode(_ source: CGImageSource, maxDimension: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }

    func remove(clip: UUID, track: UUID) {
        try? FileManager.default.removeItem(at: url(clip: clip, track: track))
    }

    func removeAll(track: UUID) {
        try? FileManager.default.removeItem(at: root.appending(path: track.uuidString))
    }

    private static func downsize(_ image: UIImage) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > maxDimension else { return image }
        let scale = maxDimension / longest
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
