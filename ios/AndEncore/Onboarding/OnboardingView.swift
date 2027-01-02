import AndEncoreKit
import SwiftUI

/// The first run: what the app does, the first clip, why reminders, and only then the account. No form:
/// every setting has a default, and changing it can wait.
struct OnboardingView: View {
    enum Step: Equatable {
        case introduction, camera, reminders
        case signIn(SignInStep.Reason)
    }

    @Environment(AppModel.self) private var model
    @State private var step: Step

    init(milestones: Milestones) {
        // Whoever left halfway carries on from there...
        let step: Step = if milestones.firstTrack != nil {
            milestones.explainedReminders ? .signIn(.firstClip) : .reminders
        } else {
            milestones.hasSignedIn ? .signIn(.returning) : .introduction
        }
        _step = State(initialValue: step)
    }

    var body: some View {
        Group {
            if model.pendingInvite != nil {
                // They came for someone else's track, and don't need one of their own.
                SignInStep(reason: .invited, back: nil)
            } else {
                switch step {
                case .introduction:
                    Introduction(filmClip: { go(to: .camera) }, signIn: { go(to: .signIn(.returning)) })
                case .camera:
                    CaptureView(track: Track(name: "")) { clip, isSelfie in
                        await model.startFirstTrack(with: clip, isSelfie: isSelfie)
                        go(to: .reminders)
                    }
                case .reminders:
                    RemindersExplanation(tracks: [Track(name: "")]) { go(to: .signIn(.firstClip)) }
                case .signIn(let reason):
                    SignInStep(reason: reason, back: reason == .returning ? { go(to: .introduction) } : nil)
                }
            }
        }
        .transition(.opacity)
        // Posters keep their proportions; past this size, their words would push the drawing out.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func go(to step: Step) {
        withAnimation(.easeInOut(duration: 0.25)) { self.step = step }
    }
}

/// Film, stop, play: one poster each, in the shape and colour that thing has in the app.
private struct Introduction: View {
    let filmClip: () -> Void
    let signIn: () -> Void
    @State private var page = 0

    var body: some View {
        TabView(selection: $page) {
            Poster(
                ground: .lensBlue, text: .chalk, title: "One clip\na day",
                message: "A second or two of whatever today looks like. Your child, your street, the dog.",
                step: 0
            ) { LensDrawing() } buttons: {
                Button("Next") { show(1) }.buttonStyle(.block(.chalk, text: .coal))
                PlainButton("I already have an account", action: signIn)
            }
            .tag(0)
            Poster(
                ground: .frameRed, text: .chalk, title: "It stops\nby itself",
                message: "Tap once. A second and a half later you’re done, and the camera too. Nothing to cut.",
                step: 1
            ) { StopDrawing(isPlaying: page == 1) } buttons: {
                Button("Next") { show(2) }.buttonStyle(.block(.chalk, text: .coal))
                PlainButton("Skip to the camera", action: filmClip)
            }
            .tag(1)
            Poster(
                ground: .playYellow, text: .coal, title: "Then\npress play",
                message: "They run on, one after the other. A year is a nine-minute film, and it starts today.",
                step: 2
            ) { PlayDrawing(isPlaying: page == 2) } buttons: {
                Button("Take the first clip", action: filmClip).buttonStyle(.block(.coal, text: .chalk))
                // Keeps the big button where it was on the pages before.
                PlainButton("Next") {}.hidden()
            }
            .tag(2)
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .ignoresSafeArea()
        .preferredColorScheme(page == 2 ? .light : .dark)
    }

    private func show(_ page: Int) {
        withAnimation { self.page = page }
    }
}

/// A coloured page: a drawing that runs off the edges, big words, and what to do next.
struct Poster<Drawing: View, Buttons: View>: View {
    let ground: Color
    let text: Color
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    var step: Int?
    @ViewBuilder var drawing: Drawing
    @ViewBuilder var buttons: Buttons

    var body: some View {
        GeometryReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                drawing
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 12) {
                    if let step { Steps(current: step) }
                    Text(title)
                        .font(.poster)
                        .textCase(.lowercase)
                        .minimumScaleFactor(0.7)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(message)
                        .font(.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 24)
                .padding(.top, 24)
                VStack(spacing: 4) { buttons }
                    .padding(.horizontal, 24)
                    .padding(.top, 20)
                    .padding(.bottom, max(Self.safeArea.bottom, 16))
            }
            .foregroundStyle(text)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .background(ground)
        .ignoresSafeArea()
    }

    /// Pages in a TabView don't all get the safe area, so it is read from the window.
    @MainActor
    private static var safeArea: UIEdgeInsets { UIApplication.shared.activeWindow?.safeAreaInsets ?? .zero }
}

/// Where we are, in the three shapes.
private struct Steps: View {
    let current: Int

    var body: some View {
        HStack(spacing: 10) {
            shape(Circle(), 0)
            shape(Rectangle(), 1)
            shape(Triangle(), 2)
        }
        .accessibilityElement()
        .accessibilityLabel("Page \(current + 1) of 3")
    }

    private func shape(_ shape: some Shape, _ step: Int) -> some View {
        shape
            .stroke(lineWidth: 2)
            .background { if step == current { shape.fill() } }
            .frame(width: 14, height: 14)
    }
}

struct PlainButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    init(_ title: LocalizedStringKey, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).font(.small).underline().frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
