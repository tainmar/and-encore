import Foundation

/// Where a track's pixels live. Only `andEncoreCloud` keeps them on the and-encore server.
public enum StorageKind: String, Codable, CaseIterable, Sendable {
    case andEncoreCloud = "and_encore_cloud"
    case icloud
    case googleDrive = "google_drive"
}

public enum ReminderMode: String, Codable, CaseIterable, Sendable {
    case off, fixed, random
}

/// Times are "HH:mm" in the track's time zone; weekdays are ISO (1 = Monday), empty = every day.
public struct Reminder: Codable, Equatable, Sendable {
    public var mode: ReminderMode
    public var at: String?
    public var from: String?
    public var until: String?
    public var weekdays: [Int]

    public init(mode: ReminderMode, at: String? = nil, from: String? = nil, until: String? = nil, weekdays: [Int] = []) {
        self.mode = mode
        self.at = at
        self.from = from
        self.until = until
        self.weekdays = weekdays
    }

    /// Random, so the clips catch real days and not the same pose at the same hour. The server uses the same.
    public static let `default` = Reminder(mode: .random, from: "09:00", until: "20:00")

    /// Fills in the times this mode needs, so what the pickers show is also what gets saved.
    public mutating func fillInTimes() {
        switch mode {
        case .off: break
        case .fixed: at = at ?? "09:00"
        case .random:
            from = from ?? Self.default.from
            until = until ?? Self.default.until
        }
    }
}

public enum Role: String, Codable, Sendable {
    case owner, contributor
}

/// Another person on a track. The server never shares other people's email addresses.
public struct Person: Codable, Identifiable, Equatable, Sendable {
    public var id: Int
    public var name: String

    public init(id: Int, name: String) {
        self.id = id
        self.name = name
    }

    public var displayName: String { name.isEmpty ? "Someone" : name }
}

/// A track as the signed-in person sees it. `name` through `timezone` are shared and only the owner
/// edits them; `reminder`, `position` and `notifyNewClips` are this person's own.
public struct Track: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var storage: StorageKind
    /// How long the camera films, in milliseconds. See `ClipLength`.
    public var clipMs: Int
    public var reminder: Reminder
    public var timezone: String
    public var position: Int
    public var notifyNewClips: Bool
    public private(set) var role: Role
    public private(set) var owner: Person?
    public private(set) var membersCount: Int

    public init(
        id: UUID = UUID(),
        name: String,
        // It follows the person to a new phone...
        storage: StorageKind = .icloud,
        clipMs: Int = ClipLength.standard,
        reminder: Reminder = .default,
        timezone: String = TimeZone.current.identifier,
        position: Int = 0
    ) {
        self.id = id
        self.name = name
        self.storage = storage
        self.clipMs = clipMs
        self.reminder = reminder
        self.timezone = timezone
        self.position = position
        self.notifyNewClips = true
        self.role = .owner
        self.owner = nil
        self.membersCount = 1
    }

    public var timeZone: TimeZone { TimeZone(identifier: timezone) ?? .current }
    public var isOwner: Bool { role == .owner }
    public var isShared: Bool { membersCount > 1 }

    /// Writes only what a client may send: role, owner and member count are the server's to say.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(storage, forKey: .storage)
        try c.encode(clipMs, forKey: .clipMs)
        try c.encode(reminder, forKey: .reminder)
        try c.encode(timezone, forKey: .timezone)
        try c.encode(position, forKey: .position)
        try c.encode(notifyNewClips, forKey: .notifyNewClips)
    }

    /// What a contributor may change on a shared track.
    public var personalSettings: PersonalSettings {
        PersonalSettings(reminder: reminder, position: position, notifyNewClips: notifyNewClips)
    }
}

public struct PersonalSettings: Codable, Equatable, Sendable {
    public var reminder: Reminder
    public var position: Int
    public var notifyNewClips: Bool
}

public struct Member: Codable, Identifiable, Equatable, Sendable {
    /// The membership to delete to remove this person, or to leave. Nil only for a legacy owner row.
    public var id: Int?
    public var user: Person
    public var role: Role
    public var joinedAt: Date
}

public struct Invite: Codable, Identifiable, Equatable, Sendable {
    public var id: Int
    public var hint: String
    public var expiresAt: Date
    public var maxUses: Int?
    public var uses: Int
    /// Present only in the response that created the invite.
    public var code: String?
    public var url: URL?
}

public struct InvitePreview: Codable, Equatable, Sendable {
    public var trackName: String
    public var owner: Person
    public var membersCount: Int
    public var expiresAt: Date
}

public enum ClipSource: String, Codable, Sendable {
    case camera, library, api
}

public struct Clip: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var trackId: UUID
    public var filmedOn: Day
    public var capturedAt: Date
    public var source: ClipSource
    /// Who added it; nil once that person deleted their account.
    public var uploadedBy: Int?
    public var contentType: String?
    public var deviceRef: String?
    public var durationMs: Int
    /// As it plays, so after any turn the file asks for.
    public var width: Int
    public var height: Int
    public var note: String?
    public var hasBlob: Bool
    public var downloadUrl: URL?
    /// One picture with the beginning, the middle and the end side by side. Much smaller than the clip.
    public var stripUrl: URL?
    public var updatedAt: Date?
    /// Set while the clip is in Recently Deleted.
    public var deletedAt: Date?
}

public extension Clip {
    /// A clip this phone just took, before the server knows about it.
    init(id: UUID, trackId: UUID, filmedOn: Day, capturedAt: Date, source: ClipSource, shape: ClipShape) {
        self.init(
            id: id, trackId: trackId, filmedOn: filmedOn, capturedAt: capturedAt, source: source,
            uploadedBy: nil, contentType: nil, deviceRef: nil,
            durationMs: shape.durationMs, width: shape.width, height: shape.height, note: nil,
            hasBlob: false, downloadUrl: nil, stripUrl: nil, updatedAt: nil, deletedAt: nil
        )
    }
}

/// Recently Deleted: everything here is erased for good at `purgesAt`, 7 days after deletion.
public struct RecentlyDeleted: Decodable, Sendable {
    public var tracks: [DeletedTrack]
    public var clips: [DeletedClip]

    public init(tracks: [DeletedTrack] = [], clips: [DeletedClip] = []) {
        self.tracks = tracks
        self.clips = clips
    }
}

public struct DeletedTrack: Decodable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var storage: StorageKind
    public var clipsCount: Int
    public var deletedAt: Date
    public var purgesAt: Date
}

public struct DeletedClip: Decodable, Identifiable, Equatable, Sendable {
    public var clip: Clip
    public var purgesAt: Date
    public var id: UUID { clip.id }

    enum CodingKeys: String, CodingKey { case purgesAt }

    public init(from decoder: Decoder) throws {
        clip = try Clip(from: decoder)
        purgesAt = try decoder.container(keyedBy: CodingKeys.self).decode(Date.self, forKey: .purgesAt)
    }
}

public extension Date {
    /// "6 days left", "1 day left", "less than a day left" for Recently Deleted rows.
    func daysLeft(from now: Date = Date()) -> String {
        let days = Int(timeIntervalSince(now) / 86_400)
        switch days {
        case ..<1: return "less than a day left"
        case 1: return "1 day left"
        default: return "\(days) days left"
        }
    }
}

public struct User: Codable, Equatable, Sendable {
    public var id: Int
    public var name: String
    public var email: String?
}

/// An AI agent the person let in, by signing in where the agent runs.
public struct Connection: Codable, Identifiable, Equatable, Sendable {
    public var id: Int
    public var name: String
    public var lastUsedAt: Date?
    public var createdAt: Date
}
