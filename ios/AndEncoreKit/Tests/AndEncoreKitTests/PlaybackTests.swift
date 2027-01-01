import Foundation
import Testing
@testable import AndEncoreKit

struct PlaybackTests {
    func clip(_ day: String, _ time: String, aligned: Bool = false) -> Clip {
        Clip(
            id: UUID(), trackId: UUID(), filmedOn: Day(day)!,
            capturedAt: ISO8601DateFormatter().date(from: "\(day)T\(time):00Z")!,
            source: .camera, uploadedBy: nil, contentType: nil, deviceRef: nil,
            alignment: aligned
                ? Alignment(leftEye: Point(x: 0.4, y: 0.4), rightEye: Point(x: 0.6, y: 0.4), confidence: 0.9, detector: "t")
                : nil,
            note: nil, hasBlob: false, downloadUrl: nil, updatedAt: nil
        )
    }

    @Test func everyClipPlaysAllOfThemInCaptureOrder() {
        let clips = [clip("2025-01-02", "18:00"), clip("2025-01-01", "09:00"), clip("2025-01-02", "07:00")]
        let frames = Playback.frames(clips, mode: .everyClip)

        #expect(frames.count == 3)
        #expect(frames.map(\.capturedAt) == frames.map(\.capturedAt).sorted())
    }

    @Test func onePerDayPrefersAnAlignedClip() {
        let morningBlur = clip("2025-01-02", "07:00")
        let noonFace = clip("2025-01-02", "12:00", aligned: true)
        let clips = [clip("2025-01-01", "09:00"), morningBlur, noonFace, clip("2025-01-03", "08:00")]

        let frames = Playback.frames(clips, mode: .onePerDay)

        #expect(frames.map(\.filmedOn.description) == ["2025-01-01", "2025-01-02", "2025-01-03"])
        #expect(frames[1].id == noonFace.id)
        #expect(Playback.dayCount(clips) == 3)
    }
}
