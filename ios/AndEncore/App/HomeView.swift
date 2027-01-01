import AndEncoreKit
import SwiftUI

/// The first screen once signed in. With one track, that is the track itself: nobody has to know that
/// there can be several until they want a second one.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var sheet: HomeSheet?
    @State private var takingFirst = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            root
                .background(Color.paper)
                .toolbar(.hidden, for: .navigationBar)
                // Without a navigation bar, what scrolls up would run into the clock.
                .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 0).background(Color.paper) }
                .safeAreaInset(edge: .bottom) { waitingUploads }
                .navigationDestination(for: UUID.self) { id in
                    if let track = model.tracks.first(where: { $0.id == id }) {
                        TrackDetailView(track: track)
                    } else {
                        Notice(title: "Gone", message: "This track is no longer here.") {}
                    }
                }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .newTrack: TrackEditorView(track: Track(name: "", position: model.tracks.count))
            case .join: JoinView(code: nil)
            case .settings: SettingsView()
            case .reminders: RemindersExplanation(tracks: model.tracks) { self.sheet = nil }
            }
        }
        .sheet(item: $model.pendingInvite) { code in JoinView(code: code) }
        .sheet(item: $model.reviewedRequest) { request in ExportRequestView(requestID: request.id) }
        .fullScreenCover(item: $model.camera, onDismiss: { model.cameraChoice = nil }) { track in CaptureView(track: track) }
        .sheet(item: $model.unsorted) { clip in UnsortedClipView(clip: clip) }
        .fullScreenCover(isPresented: $takingFirst) {
            CaptureView(track: Track(name: "")) { clip, isSelfie in
                takingFirst = false
                await model.startFirstTrack(with: clip, isSelfie: isSelfie)
            }
        }
        // After whatever else wants the screen, such as the invite that brought them here...
        .task(id: model.needsReminderExplanation && model.pendingInvite == nil) {
            if model.needsReminderExplanation && model.pendingInvite == nil && sheet == nil { sheet = .reminders }
        }
    }

    @ViewBuilder
    private var root: some View {
        if let only = model.tracks.first, model.tracks.count == 1 {
            TrackDetailView(track: only, home: HomeActions(show: { sheet = $0 }))
        } else if !model.tracks.isEmpty {
            TrackListView(actions: HomeActions(show: { sheet = $0 }))
        } else if model.hasLoaded {
            VStack(spacing: 0) {
                HomeHeader { menu }
                Spacer()
                Notice(title: "Day one", message: "Film a moment today and another tomorrow. That's already a film.") {
                    Button("Take the first clip") { takingFirst = true }.buttonStyle(.block(.lensBlue, text: .chalk))
                }
                Spacer()
            }
        } else if model.isUnreachable {
            Notice(title: "No connection", message: "& encore can't reach your clips right now.") {
                Button("Try again") { Task { await model.sync() } }.buttonStyle(.block)
            }
            .frame(maxHeight: .infinity)
        } else {
            Mark(blinks: true).frame(width: 140)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement()
                .accessibilityLabel("Loading")
        }
    }

    private var menu: some View {
        Menu {
            Button("Join with a code", systemImage: "person.2") { sheet = .join }
            Button("Settings", systemImage: "gearshape") { sheet = .settings }
        } label: { HeaderIcon(systemName: "ellipsis") }
            .accessibilityLabel("More")
    }

    @ViewBuilder
    private var waitingUploads: some View {
        if model.isUploading {
            Label("Uploading. You can keep using & encore", systemImage: "arrow.up")
                .font(.small)
                .foregroundStyle(Color.paper)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Color.ink)
        } else if !model.waiting.isEmpty && !model.isSyncing {
            Button { Task { await model.sync() } } label: {
                Label("^[\(model.waiting.count) clip](inflect: true) waiting to upload. Try again", systemImage: "arrow.triangle.2.circlepath")
                    .font(.small)
                    .foregroundStyle(Color.paper)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color.ink)
            }
            .buttonStyle(.tile)
        }
    }
}

enum HomeSheet: String, Identifiable {
    case newTrack, join, settings, reminders
    var id: String { rawValue }
}

/// What a home screen can open. Nil on a track's screen means that it isn't the home screen.
struct HomeActions {
    let show: (HomeSheet) -> Void
}

struct HomeHeader<Actions: View>: View {
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            Mark().frame(width: 36)
            Text(verbatim: "& encore").font(.heading).lineLimit(1).minimumScaleFactor(0.6)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            actions
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .padding(.vertical, 8)
    }
}

struct HeaderIcon: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 20, weight: .bold))
            .foregroundStyle(Color.ink)
            .frame(width: 48, height: 48)
            .contentShape(Rectangle())
    }
}
