import AndEncoreKit
import Foundation

extension Reminder {
    /// "Random reminder, 9:00 – 20:00", in the phone's own way of writing times.
    var text: String {
        switch mode {
        case .off: "No reminder"
        case .fixed: "Reminder at \(Self.time(at))"
        case .random: "Random reminder, \(Self.time(from)) – \(Self.time(until))"
        }
    }

    static func time(_ hhmm: String?) -> String {
        guard let minutes = hhmm.flatMap(ReminderPlanner.parseMinutes),
              let date = Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date())
        else { return "" }
        return date.formatted(date: .omitted, time: .shortened)
    }
}
