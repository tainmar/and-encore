import Foundation

/// What a camera needs to know about a track. The app hands these to iOS, for the shortcuts on its icon and for
/// the camera on the Lock Screen, which can't reach anything else of the app's.
public struct CameraTrack: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    /// How long its camera films.
    public let clipMs: Int
    public let timezone: String
    /// The day of its newest clip.
    public var lastDay: Day?

    public init(_ track: Track, lastDay: Day?) {
        id = track.id
        // The server allows long names, and iOS takes only 4 KB for all tracks together...
        name = String(track.name.prefix(60))
        clipMs = track.clipMs
        timezone = track.timezone
        self.lastDay = lastDay
    }

    /// Enough to open the camera before the server has answered. Its storage and reminder are guesses.
    public var track: Track { Track(id: id, name: name, clipMs: clipMs, timezone: timezone) }

    public func isTaken(at date: Date) -> Bool {
        lastDay == day(of: date)
    }

    public func day(of date: Date) -> Day {
        Day(date, in: TimeZone(identifier: timezone) ?? .current)
    }
}

public extension [CameraTrack] {
    /// The one to start with when nobody said which: the first that still needs today's clip.
    func suggested(at date: Date) -> CameraTrack? {
        first { !$0.isTaken(at: date) } ?? first
    }

    /// The `count` tracks with the newest clips, in the order they already had, so that each keeps its place.
    func mostRecent(_ count: Int) -> [CameraTrack] {
        let never = Day(year: 0, month: 1, day: 1)
        let chosen = enumerated()
            .sorted { ($1.element.lastDay ?? never, $0.offset) < ($0.element.lastDay ?? never, $1.offset) }
            .prefix(count).map(\.element.id)
        return filter { chosen.contains($0.id) }
    }

    /// As many as fit in `bytes`.
    func fitting(_ bytes: Int) -> [CameraTrack] {
        var kept = self
        while !kept.isEmpty, (try? JSONEncoder().encode(kept).count) ?? .max > bytes { kept = kept.mostRecent(kept.count - 1) }
        return kept
    }
}
