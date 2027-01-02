import AndEncoreKit
import Foundation

/// A clip taken on this phone that hasn't fully landed yet. Its video sits next to the
/// outbox index until the server has the record (and, for cloud tracks, the video too).
struct PendingCapture: Codable, Identifiable {
    let id: UUID
    let track: UUID
    let day: Day
    let capturedAt: Date
    let source: ClipSource
    let shape: ClipShape
    var queuedAt = Date()
    /// Set once the video is in the track's own storage (iCloud, Drive).
    var deviceRef: String?

    var clip: Clip {
        Clip(id: id, trackId: track, filmedOn: day, capturedAt: capturedAt, source: source, shape: shape)
    }

    /// The track is gone, this person left it, the ID belongs to another track, or the server says
    /// the request itself is invalid. Retrying can't change any of those answers.
    static func refusedForGood(_ status: Int) -> Bool {
        [403, 404, 409, 410, 422].contains(status)
    }
}

/// Durable queue of pending captures, in Application Support (never purged by the system).
actor Outbox {
    private let root = URL.applicationSupportDirectory.appending(path: "outbox")
    private var index: URL { root.appending(path: "index.json") }

    init() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// Copies `video`. On an iPhone's disk that takes no time and no space.
    func add(_ capture: PendingCapture, video: URL) throws {
        let file = root.appending(path: "\(capture.id.uuidString).\(video.pathExtension.lowercased() == "mp4" ? "mp4" : "mov")")
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.copyItem(at: video, to: file)
        // So that it can go up while the phone is locked...
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path)
        try update(capture)
    }

    func update(_ capture: PendingCapture) throws {
        try save(all().filter { $0.id != capture.id } + [capture])
    }

    func remove(_ id: UUID) {
        try? save(all().filter { $0.id != id })
        try? FileManager.default.removeItem(at: video(for: id))
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func video(for id: UUID) -> URL {
        let mp4 = root.appending(path: "\(id.uuidString).mp4")
        return FileManager.default.fileExists(atPath: mp4.path) ? mp4 : root.appending(path: "\(id.uuidString).mov")
    }

    func capture(_ id: UUID) -> PendingCapture? {
        all().first { $0.id == id }
    }

    func all() -> [PendingCapture] {
        (try? Data(contentsOf: index)).flatMap { try? JSONDecoder().decode([PendingCapture].self, from: $0) } ?? []
    }

    private func save(_ pending: [PendingCapture]) throws {
        try JSONEncoder().encode(pending).write(to: index, options: .atomic)
    }
}
