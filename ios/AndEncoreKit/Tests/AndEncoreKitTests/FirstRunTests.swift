import Foundation
import Testing
@testable import AndEncoreKit

struct FirstRunTests {
    let today = Day("2026-12-29")!

    func clip(on day: Day) -> Clip {
        Clip(id: UUID(), trackId: UUID(), filmedOn: day, capturedAt: Date(), source: .camera)
    }

    @Test func remindersAreRandomUnlessSomeoneChoosesOtherwise() {
        #expect(Track(name: "Me").reminder == Reminder(mode: .random, from: "09:00", until: "20:00"))
    }

    @Test func theFirstClipNamesTheTrack() {
        #expect(FirstTrack(subject: .person, isSelfie: true).name == "Me")
        #expect(FirstTrack(subject: .person, isSelfie: false).name == "My clips")
        #expect(FirstTrack(subject: .pet, isSelfie: false).name == "My pet")
        #expect(FirstTrack(subject: .pet, isSelfie: false).track.guides == .pet)
    }

    /// The clip already points at the track's ID, so it must survive being written down and read again.
    @Test func theFirstTrackSurvivesClosingTheAppBeforeSigningIn() throws {
        let first = FirstTrack(subject: .pet, isSelfie: false, timezone: "Europe/Paris")
        let read = try JSONDecoder().decode(FirstTrack.self, from: JSONEncoder().encode(first))
        #expect(read == first)
        #expect(read.track == first.track)
    }

    @Test func aWeekShowsTakenMissedAndOpenDays() {
        let clips = [clip(on: today.adding(days: -3)), clip(on: today.adding(days: -1))]
        #expect(Week.days(clips, today: today).map(\.mark) == [.before, .before, .before, .taken, .missed, .taken, .open])
        #expect(Week.days(clips + [clip(on: today)], today: today).last?.mark == .taken)
    }

    @Test func nothingIsMissedBeforeTheFirstClip() {
        #expect(Week.days([], today: today).map(\.mark) == Array(repeating: .before, count: 6) + [.open])
    }
}
