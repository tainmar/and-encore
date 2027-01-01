import AndEncoreKit
import SwiftUI

/// Why reminders, before iOS asks. It asks only once, so people should know what they answer.
struct RemindersExplanation: View {
    let tracks: [Track]
    let done: () -> Void
    @Environment(AppModel.self) private var model
    @State private var isAsking = false

    private var reminder: Reminder { tracks.map(\.reminder).first { $0.mode != .off } ?? .default }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RandomTimesDrawing(reminder: reminder)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 14) {
                Text(reminder.mode == .random ? "A nudge out\nof the blue" : "A nudge,\nonce a day")
                    .font(.poster)
                    .textCase(.lowercase)
                    .minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                if reminder.mode == .random {
                    point(Circle(), .lensBlue, "One reminder a day, at a random time from \(Reminder.time(reminder.from)) to \(Reminder.time(reminder.until)).")
                    point(Rectangle(), .frameRed, "Random, because a surprise catches your real days. A fixed hour gives the same clip every time.")
                } else {
                    point(Circle(), .lensBlue, "One reminder a day, at \(Reminder.time(reminder.at)).")
                    point(Rectangle(), .frameRed, "A clip a day is easy to do and just as easy to forget.")
                }
                point(Triangle(), .playYellow, "Quiet once today’s clip is taken. No ads, no streaks to keep.")
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 24)
            VStack(spacing: 4) {
                Button("Allow reminders") {
                    isAsking = true
                    Task {
                        await model.allowReminders()
                        done()
                    }
                }
                .buttonStyle(.block)
                PlainButton("Not now") {
                    Task {
                        await model.skipReminders()
                        done()
                    }
                }
            }
            .disabled(isAsking)
            .padding(.horizontal, 24)
            .padding(.top, 24)
            .padding(.bottom, 8)
        }
        .foregroundStyle(Color.ink)
        .background(Color.paper)
        .interactiveDismissDisabled()
    }

    private func point(_ shape: some Shape, _ color: Color, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            shape.fill(color).frame(width: 13, height: 13)
            Text(text).font(.text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
