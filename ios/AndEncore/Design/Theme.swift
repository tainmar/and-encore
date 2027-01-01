import SwiftUI
import UIKit

/// The look is Bauhaus, by its own rule: Kandinsky gave each basic shape one colour. The app does three
/// things, and each keeps its shape and colour everywhere. Filming is the blue circle (a lens), a clip is the
/// red square (a frame), playing is the yellow triangle. There are two triangles in the mark: and encore.
/// Corners are square, type is Futura, big type is lowercase.
extension Color {
    // The pigments are the same in light and dark.
    static let lensBlue = Color(red: 0.106, green: 0.302, blue: 0.631)
    static let frameRed = Color(red: 0.843, green: 0.149, blue: 0.118)
    static let playYellow = Color(red: 0.961, green: 0.718, blue: 0)
    static let coal = Color(white: 0.08)
    static let chalk = Color(red: 0.965, green: 0.957, blue: 0.937)

    // Page and text swap.
    static let paper = Color(light: .chalk, dark: .coal)
    static let ink = Color(light: .coal, dark: .chalk)
    static let softInk = ink.opacity(0.66)

    private init(light: Color, dark: Color) {
        let (light, dark) = (UIColor(light), UIColor(dark))
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
}

extension Font {
    static let poster = futura(46, .largeTitle, bold: true).leading(.tight)
    static let heading = futura(26, .title, bold: true)
    static let strong = futura(18, .headline, bold: true)
    static let text = futura(17, .body)
    static let small = futura(15, .subheadline)
    static let tiny = futura(13, .caption)

    /// Comes with iOS, and follows the person's text size.
    static func futura(_ size: CGFloat, _ style: Font.TextStyle, bold: Bool = false) -> Font {
        .custom(bold ? "Futura-Bold" : "Futura-Medium", size: size, relativeTo: style)
    }
}

enum Theme {
    /// Navigation bars only take their font from UIKit.
    @MainActor
    static func applyToBars() {
        guard let title = UIFont(name: "Futura-Bold", size: 17), let large = UIFont(name: "Futura-Bold", size: 32) else { return }
        UINavigationBar.appearance().titleTextAttributes = [.font: title]
        UINavigationBar.appearance().largeTitleTextAttributes = [.font: large]
    }
}

struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

/// Lens, frame, play and play again: also a face. It blinks while the app is busy.
struct Mark: View {
    var blinks = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if blinks && !reduceMotion {
                TimelineView(.periodic(from: .now, by: 0.15)) { context in
                    shapes(shut: Int(context.date.timeIntervalSinceReferenceDate / 0.15) % 8 == 0)
                }
            } else {
                shapes(shut: false)
            }
        }
        .aspectRatio(Self.size.width / Self.size.height, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private static let size = CGSize(width: 784, height: 716)

    private func shapes(shut: Bool) -> some View {
        GeometryReader { proxy in
            let unit = proxy.size.width / Self.size.width
            Circle().fill(Color.lensBlue)
                .frame(width: 344 * unit, height: 344 * unit)
                .scaleEffect(y: shut ? 0.12 : 1)
                .position(x: 172 * unit, y: 172 * unit)
            Rectangle().fill(Color.frameRed)
                .frame(width: 344 * unit, height: 344 * unit)
                .scaleEffect(y: shut ? 0.12 : 1)
                .position(x: 612 * unit, y: 172 * unit)
            ForEach(0..<2, id: \.self) { place in
                Triangle().fill(Color.playYellow)
                    .frame(width: 312 * unit, height: 304 * unit)
                    .position(x: (236 + 312 * CGFloat(place)) * unit, y: 564 * unit)
            }
        }
    }
}

/// The camera button, wherever it is: a lens.
struct Lens: View {
    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            ZStack {
                Circle().fill(Color.chalk)
                Circle().fill(Color.coal).padding(side * 0.09)
                Circle().fill(Color.lensBlue).padding(side * 0.24)
                Circle().fill(Color.chalk).frame(width: side * 0.13).offset(x: -side * 0.1, y: -side * 0.1)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// A full-width solid button.
struct BlockButtonStyle: ButtonStyle {
    var fill: Color
    var text: Color
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.strong)
            .multilineTextAlignment(.center)
            .foregroundStyle(text)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(fill)
            .contentShape(Rectangle())
            .opacity(!isEnabled ? 0.35 : configuration.isPressed ? 0.7 : 1)
    }
}

extension ButtonStyle where Self == BlockButtonStyle {
    static var block: BlockButtonStyle { BlockButtonStyle(fill: .ink, text: .paper) }

    static func block(_ fill: Color, text: Color) -> BlockButtonStyle { BlockButtonStyle(fill: fill, text: text) }
}

/// For tiles and rows that are buttons as a whole.
struct TileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

extension ButtonStyle where Self == TileButtonStyle {
    static var tile: TileButtonStyle { TileButtonStyle() }
}

/// A segmented control with square corners.
struct BlockPicker<Value: Hashable>: View {
    let label: LocalizedStringKey
    @Binding var selection: Value
    let options: [Option]

    struct Option: Identifiable {
        let id: Value
        let title: LocalizedStringKey
    }

    init(_ label: LocalizedStringKey, selection: Binding<Value>, _ options: [(Value, LocalizedStringKey)]) {
        self.label = label
        _selection = selection
        self.options = options.map { Option(id: $0.0, title: $0.1) }
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                let isSelected = option.id == selection
                Button { selection = option.id } label: {
                    Text(option.title)
                        .font(.small)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(isSelected ? Color.paper : .ink)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(isSelected ? Color.ink : .clear)
                }
                .buttonStyle(.tile)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .overlay { Rectangle().strokeBorder(Color.ink, lineWidth: 2) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// What went wrong or is missing, in the middle of an empty screen.
struct Notice<Actions: View>: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Mark().frame(width: 120)
            Text(title).font(.poster).textCase(.lowercase).minimumScaleFactor(0.6)
            Text(message).font(.text).foregroundStyle(Color.softInk)
            actions.padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
    }
}

extension View {
    /// Settings and other lists: full-width rows on paper.
    func paperList() -> some View {
        listStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .font(.text)
            .textCase(nil)
            .navigationBarTitleDisplayMode(.inline)
    }
}
