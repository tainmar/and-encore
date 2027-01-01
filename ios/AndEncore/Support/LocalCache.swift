import AndEncoreKit
import ImageIO
import UIKit

/// A copy of every clip that plays, kept on device whatever the track's durable storage, with a picture of it.
/// A film of 300 clips straight from iCloud or Drive would be unwatchable.
actor LocalCache {
    static let shared = LocalCache()
    private static let longestSide: CGFloat = 1920

    private let root = URL.applicationSupportDirectory.appending(path: "clips")

    /// Keyed by clip ID: a day can hold any number of clips.
    private func url(_ clip: UUID, _ track: UUID, _ fileExtension: String) -> URL {
        root.appending(path: track.uuidString).appending(path: "\(clip.uuidString).\(fileExtension)")
    }

    /// Keeps a copy of `file`, and leaves that where it is. Fails on anything that isn't a video.
    @discardableResult
    func store(_ file: URL, clip: UUID, track: UUID) async throws -> URL {
        var footage = try await Footage(file)
        let isTooBig = max(footage.size.width, footage.size.height) > Self.longestSide
        if isTooBig { footage = try await footage.cut(nil) }
        defer { if isTooBig { try? FileManager.default.removeItem(at: footage.url) } }
        let poster = try await footage.picture(at: footage.duration / 2, longest: 1280)

        let target = url(clip, track, footage.url.pathExtension.lowercased() == "mp4" ? "mp4" : "mov")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try poster.jpegData(compressionQuality: 0.85)?.write(to: url(clip, track, "jpg"), options: .atomic)
        try? FileManager.default.removeItem(at: url(clip, track, "small.jpg"))
        // Under another name first: whoever looks meanwhile must not find half a clip...
        let half = target.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: half)
        try FileManager.default.copyItem(at: footage.url, to: half)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: half, to: target)
        return target
    }

    func video(clip: UUID, track: UUID) -> URL? {
        ["mov", "mp4"].map { url(clip, track, $0) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Its middle, big enough for most of the screen.
    func poster(clip: UUID, track: UUID) -> UIImage? {
        UIImage(contentsOfFile: url(clip, track, "jpg").path)
    }

    /// A grid shows hundreds at once: decoded at full size, they would exhaust the memory.
    func thumbnail(clip: UUID, track: UUID) -> UIImage? {
        ["jpg", "small.jpg"].lazy.compactMap { [self] in CGImageSourceCreateWithURL(url(clip, track, $0) as CFURL, nil) }
            .first.flatMap(Self.small)
    }

    /// The middle one of the three pictures in a strip from the server. It stands in until the clip itself is here.
    func store(strip: Data, clip: UUID, track: UUID) throws {
        guard let image = UIImage(data: strip)?.cgImage,
              let middle = image.cropping(to: CGRect(x: image.width / 3, y: 0, width: image.width / 3, height: image.height)),
              let jpeg = UIImage(cgImage: middle).jpegData(compressionQuality: 0.85)
        else { throw CocoaError(.fileReadCorruptFile) }
        let target = url(clip, track, "small.jpg")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jpeg.write(to: target, options: .atomic)
    }

    private static func small(_ source: CGImageSource) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 400,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }

    func remove(clip: UUID, track: UUID) {
        for each in ["mov", "mp4", "jpg", "small.jpg"] { try? FileManager.default.removeItem(at: url(clip, track, each)) }
    }

    func removeAll(track: UUID) {
        try? FileManager.default.removeItem(at: root.appending(path: track.uuidString))
    }
}
