import AndEncoreKit
import SwiftUI

/// A lens too wide for the page, that closes for an instant like a shutter. It stays clear of the clock.
struct LensDrawing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let side = proxy.size.height * 0.9
            ZStack {
                Circle().fill(Color.chalk).frame(width: side)
                Circle().fill(Color.coal).frame(width: side * 0.8)
                Circle().trim(from: 0, to: 0.25).stroke(Color.playYellow, lineWidth: side * 0.07)
                    .frame(width: side * 0.62)
                pupil(side)
                Circle().fill(Color.chalk).frame(width: side * 0.09).offset(x: -side * 0.1, y: -side * 0.11)
            }
            .position(x: proxy.size.width * 0.62, y: proxy.size.height - side / 2)
        }
    }

    @ViewBuilder
    private func pupil(_ side: CGFloat) -> some View {
        let circle = Circle().fill(Color.frameRed).frame(width: side * 0.4)
        if reduceMotion {
            circle
        } else {
            circle.phaseAnimator([1, 1, 0.55]) { view, scale in
                view.scaleEffect(scale)
            } animation: { scale in
                scale < 1 ? .easeIn(duration: 0.12) : .easeOut(duration: 0.9)
            }
        }
    }
}

/// A clip being filmed: the ring closes, and the picture is done. Then the next one.
struct StopDrawing: View {
    var isPlaying = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Filming, and then a moment to look at it.
    private static let filming = 1.5
    private static let whole = 2.1

    var body: some View {
        if isPlaying && !reduceMotion {
            TimelineView(.animation) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                picture(
                    look: Int((time / Self.whole).truncatingRemainder(dividingBy: 6)),
                    progress: min(1, time.truncatingRemainder(dividingBy: Self.whole) / Self.filming)
                )
            }
        } else {
            picture(look: 0, progress: 0.75)
        }
    }

    private func picture(look: Int, progress: Double) -> some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width * 0.78, proxy.size.height * 0.84)
            let isDone = progress >= 1
            ZStack {
                Circle().fill(Color.coal)
                Circle().inset(by: side * 0.045).trim(from: 0, to: progress)
                    .stroke(isDone ? Color.playYellow : .chalk, lineWidth: side * 0.05)
                    .rotationEffect(.degrees(-90))
                PaperFace(look: look)
                    .frame(height: side * 0.62)
                    .overlay { Rectangle().strokeBorder(Color.chalk, lineWidth: isDone ? 8 : 0) }
            }
            .frame(width: side, height: side)
            .position(x: proxy.size.width / 2, y: proxy.size.height - side / 2)
        }
    }
}

/// The play button twice, with the days running into it.
struct PlayDrawing: View {
    var isPlaying = true

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width * 0.9, proxy.size.height * 0.88)
            let frame = side * 0.3
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    Triangle().fill(Color.coal)
                    Triangle().fill(Color.coal)
                }
                .frame(width: side * 1.1, height: side)
                .position(x: proxy.size.width * 0.52, y: proxy.size.height * 0.52)
                EveryHalfSecond(isPlaying: isPlaying) { tick in
                    HStack(spacing: 6) {
                        ForEach(0..<6, id: \.self) { place in
                            PaperFace(look: tick + place)
                                .frame(width: frame, height: frame * 4 / 3)
                                .border(Color.coal, width: 3)
                        }
                    }
                }
                .fixedSize()
                .position(x: proxy.size.width * 0.5, y: proxy.size.height * 0.52)
            }
        }
    }
}

/// A week, one line per day from morning to evening, and the moment each reminder comes.
struct RandomTimesDrawing: View {
    let reminder: Reminder
    /// Made up: the real times stay a surprise.
    private static let moments = [0.34, 0.78, 0.12, 0.56, 0.9, 0.24, 0.66]

    var body: some View {
        GeometryReader { proxy in
            let isRandom = reminder.mode == .random
            let labels: CGFloat = isRandom ? 64 : 0
            let column = max(proxy.size.width - 48 - labels, 0) / 7
            let size = min(column * 0.86, 44)
            let height = proxy.size.height - size
            ZStack(alignment: .topLeading) {
                if isRandom {
                    Text(Reminder.time(reminder.from)).offset(x: 24, y: size / 2 - 8)
                    Text(Reminder.time(reminder.until)).offset(x: 24, y: size / 2 + height - 10)
                }
                ForEach(0..<7, id: \.self) { day in
                    let x = 24 + labels + column * (CGFloat(day) + 0.5)
                    Rectangle().fill(Color.ink).frame(width: 3, height: height)
                        .position(x: x, y: size / 2 + height / 2)
                    marker(day)
                        .frame(width: size, height: size)
                        .position(x: x, y: size / 2 + height * (isRandom ? Self.moments[day] : 0.4))
                }
            }
            .font(.tiny)
        }
    }

    @ViewBuilder
    private func marker(_ day: Int) -> some View {
        switch day % 3 {
        case 0: Circle().fill(Color.lensBlue)
        case 1: Rectangle().fill(Color.frameRed)
        default: Triangle().fill(Color.playYellow)
        }
    }
}

/// Counts up twice a second, like a slow film. Stands still for people who turned motion off.
private struct EveryHalfSecond<Content: View>: View {
    let isPlaying: Bool
    @ViewBuilder var content: (Int) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if isPlaying && !reduceMotion {
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                content(Int(context.date.timeIntervalSinceReferenceDate * 2) % 6000)
            }
        } else {
            content(0)
        }
    }
}
