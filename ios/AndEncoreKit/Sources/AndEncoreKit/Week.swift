import Foundation

/// The last seven days of a track, as its screen draws them.
public enum Week {
    public enum Mark: Equatable, Sendable {
        case taken
        case missed
        /// Today, while there is still time.
        case open
        /// Before the track's first clip: nothing was missed.
        case before
    }

    public struct Entry: Equatable, Identifiable, Sendable {
        public let day: Day
        public let mark: Mark
        public var id: Day { day }
    }

    /// Oldest first; today is last.
    public static func days(_ clips: [Clip], today: Day) -> [Entry] {
        let taken = Set(clips.map(\.filmedOn))
        let first = taken.min() ?? today
        return (0..<7).reversed().map { offset in
            let day = today.adding(days: -offset)
            let mark: Mark = taken.contains(day) ? .taken : day == today ? .open : day < first ? .before : .missed
            return Entry(day: day, mark: mark)
        }
    }
}
