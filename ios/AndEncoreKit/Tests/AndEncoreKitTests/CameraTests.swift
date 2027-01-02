import Foundation
import Testing
@testable import AndEncoreKit

struct CameraTrackTests {
    private let now = ISO8601DateFormatter().date(from: "2026-12-29T23:30:00Z")!

    private func track(_ name: String, last: String?, timezone: String = "UTC") -> CameraTrack {
        CameraTrack(Track(name: name, timezone: timezone), lastDay: last.flatMap(Day.init))
    }

    @Test func startsWithTheFirstTrackThatNeedsAClip() {
        let me = track("Me", last: "2026-12-29"), luna = track("Luna", last: "2026-12-28"), rex = track("Rex", last: nil)
        #expect([me, luna, rex].suggested(at: now)?.name == "Luna")
        #expect([me].suggested(at: now)?.name == "Me")
        #expect([CameraTrack]().suggested(at: now) == nil)
    }

    @Test func todayIsTheTracksOwn() {
        // Already the 30th in Paris...
        #expect(!track("Paris", last: "2026-12-29", timezone: "Europe/Paris").isTaken(at: now))
        #expect(track("Paris", last: "2026-12-30", timezone: "Europe/Paris").isTaken(at: now))
    }

    @Test func keepsTheMostRecentInTheirOwnOrder() {
        let tracks = [
            track("Old", last: "2025-01-01"), track("A", last: "2026-12-27"), track("New", last: nil),
            track("B", last: "2026-12-29"), track("C", last: "2026-12-28"), track("D", last: "2026-12-27"),
        ]
        #expect(tracks.mostRecent(4).map(\.name) == ["A", "B", "C", "D"])
        #expect(tracks.mostRecent(3).map(\.name) == ["A", "B", "C"])
        #expect(tracks.mostRecent(9) == tracks)
    }

    @Test func fitsInWhatIOSTakes() throws {
        let tracks = (0..<50).map { track(String(repeating: "👩‍👧", count: 200) + "\($0)", last: "2026-12-29") }
        let kept = tracks.fitting(3000)
        #expect(!kept.isEmpty)
        #expect(try JSONEncoder().encode(kept).count <= 3000)
        #expect(try JSONDecoder().decode([CameraTrack].self, from: JSONEncoder().encode(kept)) == kept)
        #expect(Array(tracks.prefix(1)).fitting(10).isEmpty)
    }
}

struct LooseClipsTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private func film(_ text: String) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(text.utf8).write(to: file)
        return file
    }
    private var phone: LooseClips { LooseClips(in: root.appendingPathComponent("phone")) }
    private var session: LooseClips { LooseClips(in: root.appendingPathComponent("session")) }

    @Test func movesClipsOver() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let first = LooseClip(track: UUID(), capturedAt: Date(timeIntervalSince1970: 1))
        let second = LooseClip(track: nil, capturedAt: Date(timeIntervalSince1970: 2))
        try session.add(second, video: film("two"))
        try session.add(first, video: film("one"))

        #expect(try phone.take(from: session) == [first, second])
        #expect(phone.all() == [first, second])
        #expect(try String(contentsOf: phone.video(of: first.id), encoding: .utf8) == "one")
        #expect(try FileManager.default.contentsOfDirectory(atPath: session.folder.path).isEmpty)
        // Running it again, as every launch does, changes nothing...
        #expect(try phone.take(from: session).isEmpty)
        #expect(phone.all().count == 2)

        try phone.remove(first.id)
        #expect(phone.all() == [second])
    }

    @Test func keepsAVideoWithoutItsNote() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let clip = LooseClip(track: UUID())
        try session.add(clip, video: film("one"))
        try FileManager.default.removeItem(at: session.folder.appendingPathComponent("\(clip.id.uuidString).json"))

        let found = try #require(try phone.take(from: session).first)
        #expect(found.id == clip.id)
        #expect(found.track == nil)
        #expect(abs(found.capturedAt.timeIntervalSince(clip.capturedAt)) < 5)
        #expect(try String(contentsOf: phone.video(of: clip.id), encoding: .utf8) == "one")
    }

    @Test func leavesClipsThatCannotBeMoved() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try session.add(LooseClip(track: nil), video: film("one"))
        // A file where the folder should be...
        try Data().write(to: phone.folder)
        #expect(throws: (any Error).self) { try phone.take(from: session) }
        #expect(session.all().count == 1)
    }

    @Test func ignoresHalfAVideo() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try phone.add(LooseClip(track: nil), video: film("one"))
        try Data().write(to: phone.folder.appendingPathComponent("\(UUID().uuidString).part"))
        #expect(phone.all().count == 1)
    }

    @Test func anAbsentFolderIsEmpty() {
        #expect(phone.all().isEmpty)
    }
}
