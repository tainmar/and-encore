import AndEncoreKit
import UserNotifications

/// Reminders are local notifications planned by `ReminderPlanner`: no push server, works offline.
/// iOS caps pending notifications at 64, so each launch/foreground re-plans the next few days.
enum NotificationScheduler {
    private static let trackKey = "reminder_track"

    static func reschedule(tracks: [Track], takenDays: [UUID: Set<Day>], now: Date = Date()) async {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()

        let days = ReminderPlanner.daysAhead(trackCount: tracks.count)
        for track in tracks {
            let fires = ReminderPlanner.upcoming(
                for: track.reminder, trackID: track.id, timeZone: track.timeZone,
                after: now, days: days, skipping: takenDays[track.id] ?? []
            )
            for fire in fires {
                let content = UNMutableNotificationContent()
                // With a single track, its name says nothing: "Me" was only ever our guess...
                content.title = tracks.count == 1 ? "Today's clip" : track.name
                content.body = prompt(for: track)
                content.sound = .default
                content.userInfo = [trackKey: track.id.uuidString]
                content.threadIdentifier = track.id.uuidString

                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, fire.date.timeIntervalSince(now)), repeats: false)
                let request = UNNotificationRequest(identifier: "\(track.id.uuidString)|\(fire.day)", content: content, trigger: trigger)
                try? await center.add(request)
            }
        }
    }

    /// iOS shows its question only once, so this comes after the app has said what reminders are for,
    /// or when someone sets one up.
    static func askPermission() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    static func permission() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// The track to clipgraph when someone taps its reminder.
    static func track(of notification: UNNotification) -> UUID? {
        (notification.request.content.userInfo[trackKey] as? String).flatMap(UUID.init(uuidString:))
    }

    static func cancelAll() {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
    }

    /// Called right after a capture so today's reminder for that track doesn't fire anyway.
    static func cancel(track: UUID, day: Day) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["\(track.uuidString)|\(day)"])
    }

    private static func prompt(for track: Track) -> String {
        switch track.subject {
        case .person: "Right here, right now. It takes ten seconds."
        case .pet: "Find them, wherever they are. It takes ten seconds."
        case .other: "Right now is a good time. It takes ten seconds."
        }
    }
}
