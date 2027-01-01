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

/// People change, the eyes stay on the line.
struct LineUpDrawing: View {
    var isPlaying = true

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height * 0.8
            let width = height * 3 / 4
            let top = proxy.size.height - height
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color.coal).frame(width: width, height: height)
                    .offset(x: (proxy.size.width - width) / 2 + 14, y: top)
                EveryHalfSecond(isPlaying: isPlaying) { PaperFace(look: $0) }
                    .frame(width: width, height: height)
                    .offset(x: (proxy.size.width - width) / 2, y: top - 14)
                let line = Path { path in
                    let y = top - 14 + height * Guides.default.eyesY
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: proxy.size.width, y: y))
                }
                // Two colours in turn: one of them shows on any background.
                line.stroke(Color.chalk, style: StrokeStyle(lineWidth: 4, dash: [12, 12]))
                line.stroke(Color.coal, style: StrokeStyle(lineWidth: 4, dash: [12, 12], dashPhase: 12))
            }
        }
    }
}

/// The play button, with the days running into it.
struct PlayDrawing: View {
    var isPlaying = true

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width * 0.9, proxy.size.height * 0.88)
            let frame = side * 0.3
            ZStack(alignment: .leading) {
                Triangle().fill(Color.coal)
                    .frame(width: side * 0.92, height: side)
                    .position(x: proxy.size.width * 0.54, y: proxy.size.height * 0.52)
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
            let column = (proxy.size.width - 48 - labels) / 7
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
