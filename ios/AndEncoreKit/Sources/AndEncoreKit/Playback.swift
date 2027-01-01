import Foundation

/// Which clips a timelapse plays. A track may hold many clips per day; playing all of them is
/// the default, and "one per day" keeps the classic steady daily rhythm.
public enum PlaybackMode: String, CaseIterable, Sendable {
    case everyClip
    case onePerDay
}

public enum Playback {
    /// Chronological order: by day, then by the moment it was taken, then by ID for a stable tie-break.
    public static func ordered(_ clips: [Clip]) -> [Clip] {
        clips.sorted { lhs, rhs in
            if lhs.filmedOn != rhs.filmedOn { return lhs.filmedOn < rhs.filmedOn }
            if lhs.capturedAt != rhs.capturedAt { return lhs.capturedAt < rhs.capturedAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    /// In `onePerDay`, each day contributes its first clip that has usable alignment, or its first
    /// clip if none does, so a blurry or turned-away frame doesn't represent the day when a better one exists.
    public static func frames(_ clips: [Clip], mode: PlaybackMode) -> [Clip] {
        let ordered = ordered(clips)
        guard mode == .onePerDay else { return ordered }

        return Dictionary(grouping: ordered, by: \.filmedOn).sorted { $0.key < $1.key }.map { _, day in
            day.first { $0.alignment.map(AlignmentMath.isPlausible) == true } ?? day[0]
        }
    }

    /// At most `count` of them, spread evenly from the first on.
    public static func sample<Element>(_ elements: [Element], count: Int) -> [Element] {
        guard elements.count > count else { return elements }
        return (0..<count).map { elements[$0 * elements.count / count] }
    }

    public static func dayCount(_ clips: [Clip]) -> Int {
        Set(clips.map(\.filmedOn)).count
    }
}
