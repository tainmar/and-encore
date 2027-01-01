import Foundation

/// The track made on the first run. Nobody fills in a form for it: every setting has a default, and all of them
/// can change later. Only what can't be worked out again is stored.
public struct FirstTrack: Codable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let timezone: String

    /// `isSelfie`: filmed with the front camera.
    public init(isSelfie: Bool, id: UUID = UUID(), timezone: String = TimeZone.current.identifier) {
        self.id = id
        self.timezone = timezone
        name = isSelfie ? "Me" : "My days"
    }

    public var track: Track { Track(id: id, name: name, timezone: timezone) }
}
