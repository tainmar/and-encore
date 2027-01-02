import AndEncoreKit
import SwiftUI
import UIKit

/// One clip over the whole screen, over and over, with its sound. Swipe sideways for the others in the order of
/// the grid, swipe down to close, tap to hide the date.
struct ClipViewer: View {
    let track: Track
    /// Takes the viewer away at once: it has faded out by then.
    let remove: () -> Void
    @Environment(AppModel.self) private var model
    @State private var state: ClipViewerState
    @State private var isShown = false

    init(clip: Clip, in track: Track, remove: @escaping () -> Void) {
        self.track = track
        self.remove = remove
        _state = State(initialValue: ClipViewerState(current: clip.id))
    }

    /// Newest first, like the grid.
    private var clips: [Clip] { (model.clips[track.id] ?? []).reversed() }
    private var current: Clip? { clips.first { $0.id == state.current } }

    var body: some View {
        ZStack(alignment: .top) {
            Color.coal.opacity(1 - min(state.drag / 400, 1)).ignoresSafeArea()
            ClipPager(ids: clips.map(\.id), state: state, drop: drop) { id in
                ClipPage(id: id, track: track, model: model, state: state, turn: turn, close: close)
            }
            .offset(y: state.drag)
            .ignoresSafeArea()
            if state.showsBar, let current { bar(for: current).opacity(state.drag > 0 ? 0 : 1) }
        }
        .foregroundStyle(Color.chalk)
        .environment(\.colorScheme, .dark)
        .opacity(isShown ? 1 : 0)
        .onAppear {
            Sound.set(.film)
            withAnimation(.easeOut(duration: 0.2)) { isShown = true }
        }
        .onDisappear { Sound.set(.quiet) }
        .statusBarHidden()
        .presentationBackground(.clear)
        .accessibilityAction(.escape, close)
        // Deleted meanwhile, by someone else or on another phone...
        .onChange(of: current == nil) { _, isGone in if isGone { close() } }
        // A reminder was tapped. The camera can't open while something else covers the screen.
        .onChange(of: model.camera != nil) { _, isWanted in if isWanted { remove() } }
    }

    private func bar(for clip: Clip) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title(of: clip)).font(.strong)
                if let uploader = model.uploaderName(of: clip, in: track) {
                    Text("Added by \(uploader)").font(.small)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 12)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 20, weight: .bold))
                    .frame(width: 48, height: 48)
            }
            .buttonStyle(.tile)
            .accessibilityLabel("Close")
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(Color.coal.opacity(0.7).ignoresSafeArea())
    }

    private func title(of clip: Clip) -> String {
        guard clips.contains(where: { $0.filmedOn == clip.filmedOn && $0.id != clip.id }) else { return clip.filmedOn.text }
        return "\(clip.filmedOn.text), \(clip.capturedAt.formatted(date: .omitted, time: .shortened))"
    }

    /// For VoiceOver, where a swipe does something else.
    private func turn(_ step: Int) {
        guard let index = clips.firstIndex(where: { $0.id == state.current }), clips.indices.contains(index + step) else { return }
        state.current = clips[index + step].id
    }

    /// The clip was let go after a swipe down: it falls off the screen, or goes back.
    private func drop(closes: Bool, height: CGFloat) {
        withAnimation(.easeOut(duration: 0.2)) {
            state.drag = closes ? height : 0
        } completion: {
            if closes { remove() }
        }
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.2)) { isShown = false } completion: { remove() }
    }
}

@MainActor
@Observable
private final class ClipViewerState {
    var current: UUID
    var showsBar = true
    /// How far down the clip has been pulled.
    var drag: CGFloat = 0

    init(current: UUID) { self.current = current }
}

private struct ClipPage: View {
    let id: UUID
    let track: Track
    let model: AppModel
    let state: ClipViewerState
    let turn: (Int) -> Void
    let close: () -> Void
    @State private var poster: UIImage?
    @State private var video: URL?
    @State private var problem: LocalizedStringKey?
    @State private var attempt = 0

    private var isCurrent: Bool { state.current == id }
    private var clip: Clip? { model.clips[track.id]?.first { $0.id == id } }

    var body: some View {
        ZStack {
            if problem == nil, poster != nil || video != nil {
                ZStack {
                    if let poster { Image(uiImage: poster).resizable().scaledToFit() }
                    // Only the one being looked at plays. The picture under it covers the moment it takes to start.
                    if let video, isCurrent { LoopingVideo(url: video, isMuted: false) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { state.showsBar.toggle() }
                .accessibilityElement()
                .accessibilityAddTraits(.isImage)
                .accessibilityLabel(clip?.filmedOn.text ?? "")
                .accessibilityAdjustableAction { turn($0 == .increment ? 1 : -1) }
                .accessibilityAction(.escape, close)
            } else if let problem {
                VStack(spacing: 16) {
                    Text(problem).font(.text).multilineTextAlignment(.center)
                    Button("Try again") { attempt += 1 }.font(.strong).underline()
                }
                .padding(24)
            } else {
                ProgressView().tint(.chalk)
            }
        }
        .foregroundStyle(Color.chalk)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .task(id: Load(isCurrent: isCurrent, attempt: attempt)) { await load() }
    }

    private func load() async {
        guard let clip, video == nil else { return }
        problem = nil
        // There long before the clip itself, when that still has to come from its storage...
        if poster == nil { poster = await model.thumbnail(for: clip, in: track) }
        do {
            guard let found = try await model.video(of: clip, in: track) else {
                problem = "This clip is no longer in its storage."
                return
            }
            let sharp = await model.poster(for: clip, in: track)
            guard !Task.isCancelled else { return }
            poster = sharp ?? poster
            video = found
        } catch {
            if !Task.isCancelled { problem = "This clip can’t be loaded right now." }
        }
    }

    private struct Load: Equatable {
        let isCurrent: Bool
        let attempt: Int
    }
}

/// UIKit's pager makes only the pages around the current one, however many clips there are.
private struct ClipPager: UIViewControllerRepresentable {
    let ids: [UUID]
    let state: ClipViewerState
    let drop: (_ closes: Bool, _ height: CGFloat) -> Void
    let page: (UUID) -> ClipPage

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let pager = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal, options: [.interPageSpacing: 20])
        pager.dataSource = context.coordinator
        pager.delegate = context.coordinator
        pager.view.backgroundColor = .clear
        pager.setViewControllers([context.coordinator.controller(for: state.current)], direction: .forward, animated: false)

        let pull = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pull))
        pull.maximumNumberOfTouches = 1
        pull.delegate = context.coordinator
        pager.view.addGestureRecognizer(pull)
        return pager
    }

    func updateUIViewController(_ pager: UIPageViewController, context: Context) {
        let coordinator = context.coordinator
        let hasChanged = coordinator.parent.ids != ids
        coordinator.parent = self
        if hasChanged {
            // The pager remembers the neighbours it was given...
            pager.dataSource = nil
            pager.dataSource = coordinator
        }
        if (pager.viewControllers?.first as? Page)?.id != state.current {
            pager.setViewControllers([coordinator.controller(for: state.current)], direction: .forward, animated: false)
        }
    }

    final class Page: UIHostingController<ClipPage> {
        let id: UUID

        init(id: UUID, content: ClipPage) {
            self.id = id
            super.init(rootView: content)
            view.backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }
    }

    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
        var parent: ClipPager

        init(_ parent: ClipPager) { self.parent = parent }

        func controller(for id: UUID) -> Page { Page(id: id, content: parent.page(id)) }

        private func neighbour(of controller: UIViewController, step: Int) -> UIViewController? {
            guard let page = controller as? Page, let index = parent.ids.firstIndex(of: page.id),
                  parent.ids.indices.contains(index + step)
            else { return nil }
            return self.controller(for: parent.ids[index + step])
        }

        func pageViewController(_ pager: UIPageViewController, viewControllerBefore controller: UIViewController) -> UIViewController? {
            neighbour(of: controller, step: -1)
        }

        func pageViewController(_ pager: UIPageViewController, viewControllerAfter controller: UIViewController) -> UIViewController? {
            neighbour(of: controller, step: 1)
        }

        func pageViewController(_ pager: UIPageViewController, didFinishAnimating finished: Bool,
                                previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            guard completed, let page = pager.viewControllers?.first as? Page else { return }
            parent.state.current = page.id
        }

        /// Only straight down: sideways is for the pager.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pull = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pull.velocity(in: nil)
            return velocity.y > abs(velocity.x)
        }

        @objc func pull(_ pull: UIPanGestureRecognizer) {
            let distance = max(0, pull.translation(in: nil).y)
            switch pull.state {
            case .changed:
                parent.state.drag = distance
            case .ended:
                let speed = pull.velocity(in: nil).y
                parent.drop(speed > 800 || (distance > 120 && speed > -100), pull.view?.bounds.height ?? 1000)
            case .cancelled, .failed:
                parent.drop(false, 0)
            default:
                break
            }
        }
    }
}
