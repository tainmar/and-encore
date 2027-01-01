import Foundation
import Testing
@testable import AndEncoreKit

struct PlaybackTests {
    func clip(_ day: String, _ time: String, width: Int = 1080, height: Int = 1920) -> Clip {
        Clip(
            id: UUID(), trackId: UUID(), filmedOn: Day(day)!,
            capturedAt: ISO8601DateFormatter().date(from: "\(day)T\(time):00Z")!,
            source: .camera, shape: ClipShape(durationMs: 1500, width: width, height: height)
        )
    }

    @Test func everyClipPlaysInTheOrderItWasFilmed() {
        let clips = [clip("2025-01-02", "18:00"), clip("2025-01-01", "09:00"), clip("2025-01-02", "07:00")]
        let film = Playback.film(clips, mode: .everyClip)

        #expect(film.count == 3)
        #expect(film.map(\.capturedAt) == film.map(\.capturedAt).sorted())
        #expect(Playback.duration(film) == 4.5)
    }

    @Test func onePerDayPlaysTheFirstOfEachDay() {
        let morning = clip("2025-01-02", "07:00")
        let clips = [clip("2025-01-02", "12:00"), clip("2025-01-01", "09:00"), morning, clip("2025-01-03", "08:00")]
        let film = Playback.film(clips, mode: .onePerDay)

        #expect(film.map(\.filmedOn.description) == ["2025-01-01", "2025-01-02", "2025-01-03"])
        #expect(film[1].id == morning.id)
        #expect(Playback.dayCount(clips) == 3)
    }

    @Test func theFilmIsAsMostClipsWereFilmed() {
        let upright = clip("2025-01-01", "09:00"), wide = clip("2025-01-01", "10:00", width: 1920, height: 1080)
        #expect(FilmCanvas(.asFilmed, for: [upright, wide]) == .upright)
        #expect(FilmCanvas(.asFilmed, for: [upright, wide, wide]) == .wide)
        #expect(FilmCanvas(.asFilmed, for: []) == .upright)
        #expect(FilmCanvas(.square, for: [wide]) == .square)
    }

    @Test func aClipOfAnotherShapeStaysWholeOrFillsTheCanvas() {
        let whole = FilmCanvas.upright.place(width: 1920, height: 1080, fills: false)
        #expect(whole.scale == 0.5625 && whole.x == 0 && whole.y == 656.25)

        let filling = FilmCanvas.upright.place(width: 1920, height: 1080, fills: true)
        #expect(abs(filling.scale - 1920 / 1080) < 1e-9 && filling.x < 0 && abs(filling.y) < 1e-9)

        #expect(FilmCanvas.upright.place(width: 1080, height: 1920, fills: false) == FilmCanvas.Place(scale: 1, x: 0, y: 0))
        #expect(FilmCanvas.upright.place(width: 0, height: 0, fills: false).scale == 1)
    }
}

struct CutTests {
    @Test func takesTheMiddle() {
        #expect(Cut.middle(of: 3, length: 1.5) == Cut(start: 0.75, length: 1.5))
        #expect(Cut.middle(of: 1.2, length: 1.5) == Cut(start: 0, length: 1.2))
    }

    @Test func staysInsideTheVideo() {
        let cut = Cut(start: 0, length: 1.5)
        #expect(cut.moved(to: 4, in: 10) == Cut(start: 4, length: 1.5))
        #expect(cut.moved(to: 9.5, in: 10).end == 10)
        #expect(cut.moved(to: -3, in: 10).start == 0)
        #expect(cut.moved(to: 1, in: 1).start == 0)
    }
}

struct ClipFileTests {
    private func file(_ brand: String) -> Data { Data([0, 0, 0, 20]) + Data("ftyp\(brand)".utf8) + Data([0, 0, 2, 0]) }

    @Test func tellsTheFormatsApartByWhatIsInside() {
        #expect(ClipFormat(of: file("isom")) == .mp4)
        #expect(ClipFormat(of: file("mp42")) == .mp4)
        #expect(ClipFormat(of: file("qt  ")) == .quickTime)
        // A slice doesn't start at 0...
        #expect(ClipFormat(of: (Data([9, 9]) + file("isom")).dropFirst(2)) == .mp4)
        #expect(ClipFormat(of: Data()) == .quickTime)
    }

    @Test func sendsTheVideoAndItsStrip() {
        let parts = ClipFile(video: file("qt  "), strip: Data([1])).parts
        #expect(parts.map(\.field) == ["clip", "strip"])
        #expect(parts.map(\.type) == ["video/quicktime", "image/jpeg"])
        #expect(ClipFile(video: file("isom"), strip: nil).parts.map(\.name) == ["clip.mp4"])
    }

    @Test func lengthsTheServerTakes() {
        #expect([899, 900, 1500, 2100, 2101].map(ClipLength.isFine) == [false, true, true, true, false])
        #expect(ClipLength.choices.allSatisfy(ClipLength.isFine))
    }
}
