import AndEncoreKit
import Foundation

/// What this phone remembers about its person. A file and not UserDefaults, which the privacy
/// manifest would have to declare.
struct Milestones: Codable, Equatable {
    /// Made before signing in; goes to the server at the next sync.
    var firstTrack: FirstTrack?
    /// After that, signing out leads back to the sign-in and not to the introduction.
    var hasSignedIn = false
    /// iOS shows its question only once, so it comes after our explanation, and that only once too.
    var explainedReminders = false
    /// "No thanks" to a second track.
    var declinedSecondTrack = false
    /// Tracks whose clips also go to an album in Apple Photos. Optional, because a file written before this
    /// existed must still open.
    var albumCopies: Set<UUID>?
    /// The tracks as they were last time, so that the camera opens at once and without a connection.
    var cameraTracks: [CameraTrack]?

    private static let file = URL.applicationSupportDirectory.appending(path: "milestones.json")

    static func load() -> Milestones {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Milestones.self, from: $0) } ?? Milestones()
    }

    func save() {
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: Self.file, options: .atomic)
    }
}
