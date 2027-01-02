import Foundation

/// Which clips a film plays. A track may hold many clips per day; playing all of them is the default, and
/// "one per day" gives every day the same weight.
public enum PlaybackMode: String, CaseIterable, Sendable {
    case everyClip
    case onePerDay
}

public enum Playback {
    /// Chronological order: by day, then by the moment it was filmed, then by ID for a stable tie-break.
    public static func ordered(_ clips: [Clip]) -> [Clip] {
        clips.sorted { lhs, rhs in
            if lhs.filmedOn != rhs.filmedOn { return lhs.filmedOn < rhs.filmedOn }
            if lhs.capturedAt != rhs.capturedAt { return lhs.capturedAt < rhs.capturedAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    /// In `onePerDay`, each day plays its first clip, as the server's export does.
    public static func film(_ clips: [Clip], mode: PlaybackMode) -> [Clip] {
        let ordered = ordered(clips)
        guard mode == .onePerDay else { return ordered }
        var days: Set<Day> = []
        return ordered.filter { days.insert($0.filmedOn).inserted }
    }

    public static func dayCount(_ clips: [Clip]) -> Int {
        Set(clips.map(\.filmedOn)).count
    }

    /// Seconds.
    public static func duration(_ clips: [Clip]) -> Double {
        Double(clips.reduce(0) { $0 + $1.durationMs }) / 1000
    }
}

/// The frame every clip of a film is put in.
public struct FilmCanvas: Equatable, Sendable {
    public enum Shape: String, CaseIterable, Sendable {
        /// The way most of the clips were filmed.
        case asFilmed
        case upright, wide, square
    }

    public let width: Double
    public let height: Double

    public static let upright = FilmCanvas(width: 1080, height: 1920)
    public static let wide = FilmCanvas(width: 1920, height: 1080)
    public static let square = FilmCanvas(width: 1080, height: 1080)

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }

    public init(_ shape: Shape, for clips: [Clip]) {
        self = switch shape {
        case .upright: .upright
        case .wide: .wide
        case .square: .square
        case .asFilmed: clips.filter { $0.width > $0.height }.count * 2 > clips.count ? .wide : .upright
        }
    }

    /// Where a clip of this size goes: in the middle, whole with bars around it, or filling the canvas with its
    /// edges cut off.
    public func place(width: Double, height: Double, fills: Bool) -> Place {
        guard width > 0, height > 0 else { return Place(scale: 1, x: 0, y: 0) }
        let (across, down) = (self.width / width, self.height / height)
        let scale = fills ? max(across, down) : min(across, down)
        return Place(scale: scale, x: (self.width - width * scale) / 2, y: (self.height - height * scale) / 2)
    }

    public struct Place: Equatable, Sendable {
        public let scale: Double
        public let x: Double
        public let y: Double
    }
}
