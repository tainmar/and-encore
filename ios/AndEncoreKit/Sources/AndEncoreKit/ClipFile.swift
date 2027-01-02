import Foundation

/// How long a clip may be. The server refuses anything else.
public enum ClipLength {
    public static let shortest = 1000
    public static let longest = 2000
    public static let standard = 1500
    public static let choices = [1000, 1500, 2000]
    /// Cameras and encoders stop a frame early or late.
    public static let slack = 100

    public static func isFine(_ milliseconds: Int) -> Bool {
        (shortest - slack...longest + slack).contains(milliseconds)
    }
}

/// What the server keeps about a clip it may never see.
public struct ClipShape: Codable, Equatable, Sendable {
    public let durationMs: Int
    public let width: Int
    public let height: Int

    public init(durationMs: Int, width: Int, height: Int) {
        self.durationMs = durationMs
        self.width = width
        self.height = height
    }
}

/// The two kinds of file a clip comes in. Told apart by what is inside, because names lie.
public enum ClipFormat: Sendable {
    case mp4, quickTime

    /// From the first 12 bytes or more.
    public init(of data: Data) {
        let brand = data.dropFirst(8).prefix(4)
        self = data.dropFirst(4).prefix(4) == Data("ftyp".utf8) && brand != Data("qt  ".utf8) ? .mp4 : .quickTime
    }

    public var fileExtension: String { self == .mp4 ? "mp4" : "mov" }
    public var contentType: String { self == .mp4 ? "video/mp4" : "video/quicktime" }
}

/// A clip on its way to the server, with the picture that stands for it there.
public struct ClipFile: Sendable {
    public let video: Data
    /// JPEG. The server can't look inside a video, so the phone that has it draws this.
    public let strip: Data?

    public init(video: Data, strip: Data?) {
        self.video = video
        self.strip = strip
    }

    var parts: [FilePart] {
        let format = ClipFormat(of: video)
        let clip = FilePart(field: "clip", name: "clip.\(format.fileExtension)", type: format.contentType, data: video)
        return [clip] + (strip.map { [FilePart(field: "strip", name: "strip.jpg", type: "image/jpeg", data: $0)] } ?? [])
    }
}

struct FilePart {
    let field: String
    let name: String
    let type: String
    let data: Data
}
