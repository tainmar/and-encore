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

/// A folder of them: a JPEG each, next to a small file that says what it is.
public struct LooseClips: Sendable {
    public let folder: URL

    public init(in folder: URL) {
        self.folder = folder
    }

    public func add(_ clip: LooseClip, jpeg: Data) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The picture last: once it is there, all of it is...
        try JSONEncoder().encode(clip).write(to: note(of: clip.id), options: .atomic)
        try jpeg.write(to: picture(of: clip.id), options: .atomic)
    }

    public func jpeg(of id: UUID) throws -> Data {
        try Data(contentsOf: picture(of: id))
    }

    public func remove(_ id: UUID) throws {
        try FileManager.default.removeItem(at: picture(of: id))
        try? FileManager.default.removeItem(at: note(of: id))
    }

    public func removeAll() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Oldest first. A picture counts even when its note is missing or unreadable.
    public func all() -> [LooseClip] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "jpg" }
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

    /// Brings over everything in `other`, and empties it. Each picture leaves only once it is safe here, so when
    /// this throws, nothing is lost and it can run again.
    @discardableResult
    public func take(from other: LooseClips) throws -> [LooseClip] {
        let clips = other.all()
        for clip in clips {
            try add(clip, jpeg: other.jpeg(of: clip.id))
            try? other.remove(clip.id)
        }
        return clips
    }

    private func picture(of id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).jpg") }
    private func note(of id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).json") }
}
