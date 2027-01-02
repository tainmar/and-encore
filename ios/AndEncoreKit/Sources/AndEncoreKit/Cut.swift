import Foundation

/// A piece of a longer video, in seconds.
public struct Cut: Equatable, Sendable {
    public var start: Double
    public var length: Double

    public init(start: Double, length: Double) {
        self.start = start
        self.length = length
    }

    public var end: Double { start + length }

    /// Most things people film happen in the middle: the start is raising the phone, the end lowering it. In a
    /// Live Photo, the middle is the photo.
    public static func middle(of duration: Double, length: Double) -> Cut {
        Cut(start: max(0, (duration - length) / 2), length: min(length, duration))
    }

    /// The same length, moved so that it stays inside the video.
    public func moved(to start: Double, in duration: Double) -> Cut {
        Cut(start: min(max(0, start), max(0, duration - length)), length: length)
    }
}
