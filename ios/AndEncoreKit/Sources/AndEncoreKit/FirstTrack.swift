import Foundation

/// The track made on the first run. Nobody fills in a form for it: the first clip says enough to
/// pick good settings, and all of them can change later. Only what can't be worked out again is stored.
public struct FirstTrack: Codable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let subject: Subject
    public let timezone: String

    /// `isSelfie`: taken with the front camera.
    public init(subject: Subject, isSelfie: Bool, id: UUID = UUID(), timezone: String = TimeZone.current.identifier) {
        self.id = id
        self.subject = subject
        self.timezone = timezone
        name = switch subject {
        case .pet: "My pet"
        case .person where isSelfie: "Me"
        case .person, .other: "My clips"
        }
    }

    public var track: Track {
        Track(id: id, name: name, subject: subject, guides: subject == .pet ? .pet : .default, timezone: timezone)
    }
}
