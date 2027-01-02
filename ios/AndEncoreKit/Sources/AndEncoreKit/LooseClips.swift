import Foundation

/// A clip that isn't in a track yet: taken on the Lock Screen, where the app's own storage is out of reach, or
/// before the app had heard from the server which tracks there are.
public struct LooseClip: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    /// Nil when the camera didn't know any track.
    public let track: UUID?
    public let capturedAt: Date

    public init(id: UUID = UUID(), track: UUID?, capturedAt: Date = Date()) {
        self.id = id
        self.track = track
        self.capturedAt = capturedAt
    }
}

/// A folder of them: a video each, next to a small file that says what it is.
public struct LooseClips: Sendable {
    public let folder: URL

    public init(in folder: URL) {
        self.folder = folder
    }

    /// Moves `video` here. It can be a big file, so it is never read.
    public func add(_ clip: LooseClip, video: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The video last: once it is there, all of it is...
        try JSONEncoder().encode(clip).write(to: note(of: clip.id), options: .atomic)
        let (place, half) = (self.video(of: clip.id), folder.appendingPathComponent("\(clip.id.uuidString).part"))
        try? FileManager.default.removeItem(at: half)
        // From another disk this is a copy, which can stop halfway. Only a whole one gets its real name...
        try FileManager.default.moveItem(at: video, to: half)
        try? FileManager.default.removeItem(at: place)
        try FileManager.default.moveItem(at: half, to: place)
    }

    public func remove(_ id: UUID) throws {
        try FileManager.default.removeItem(at: video(of: id))
        try? FileManager.default.removeItem(at: note(of: id))
    }

    public func removeAll() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Oldest first. A video counts even when its note is missing or unreadable.
    public func all() -> [LooseClip] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "mov" }
            .compactMap { file in
                guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { return nil }
                if let data = try? Data(contentsOf: note(of: id)), let clip = try? JSONDecoder().decode(LooseClip.self, from: data) {
                    return clip
                }
                // Not the file's own date: Apple wants a declared reason for reading that, in each extension too...
                return LooseClip(id: id, track: nil)
            }
            .sorted { $0.capturedAt < $1.capturedAt }
    }

    /// Brings over everything in `other`, and empties it. Each video leaves only once it is safe here, so when
    /// this throws, nothing is lost and it can run again.
    @discardableResult
    public func take(from other: LooseClips) throws -> [LooseClip] {
        let clips = other.all()
        for clip in clips {
            try add(clip, video: other.video(of: clip.id))
            try? FileManager.default.removeItem(at: other.note(of: clip.id))
        }
        return clips
    }

    public func video(of id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).mov") }
    private func note(of id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).json") }
}
