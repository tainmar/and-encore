import AndEncoreKit
import SwiftUI

/// The home screen from the second track on.
struct TrackListView: View {
    let actions: HomeActions
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                HomeHeader {
                    Button { actions.show(.settings) } label: { HeaderIcon(systemName: "gearshape.fill") }
                        .accessibilityLabel("Settings")
                    Menu {
                        Button("New track", systemImage: "plus") { actions.show(.newTrack) }
                        Button("Join with a code", systemImage: "person.2") { actions.show(.join) }
                    } label: { HeaderIcon(systemName: "plus") }
                        .accessibilityLabel("Add")
                }
                ExportRequestRows()
                Rule()
                ForEach(model.tracks) { track in
                    TrackRow(track: track)
                    Rule()
                }
                RemindersOffRow().padding(.top, 16)
            }
        }
        .refreshable { await model.sync() }
    }
}

/// A thick line from edge to edge.
struct Rule: View {
    var body: some View { Rectangle().fill(Color.ink).frame(height: 3).accessibilityHidden(true) }
}

/// Agents waiting for an answer, or being sent clips.
struct ExportRequestRows: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ForEach(model.exportRequests) { request in
            Button { model.reviewedRequest = request } label: {
                Text(title(of: request))
                    .font(.strong)
                    .foregroundStyle(Color.coal)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .padding(.horizontal, 16)
                    .background(Color.playYellow)
            }
            .buttonStyle(.tile)
        }
    }

    private func title(of request: ExportRequest) -> String {
        switch request.status {
        case .waitingForApproval: "“\(request.requestedBy)” is asking for clips"
        case .copying: "Sending clips to “\(request.requestedBy)”"
        default: "“\(request.requestedBy)” can download your clips"
        }
    }
}

/// Only there when someone wants reminders that iOS holds back.
struct RemindersOffRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        if model.reminderPermission != nil, !model.remindersAreAllowed, model.tracks.contains(where: { $0.reminder.mode != .off }) {
            Button {
                if model.reminderPermission == .denied {
                    openURL(URL(string: UIApplication.openNotificationSettingsURLString)!)
                } else {
                    Task { await model.allowReminders() }
                }
            } label: {
                HStack {
                    Text("Reminders are off")
                    Spacer()
                    Text("Turn on").font(.strong).underline()
                }
                .font(.text)
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 16)
                .frame(minHeight: 48)
            }
            .buttonStyle(.tile)
        }
    }
}

private struct TrackRow: View {
    let track: Track
    @Environment(AppModel.self) private var model
    @State private var thumbnail: UIImage?

    var body: some View {
        let clips = model.clips[track.id] ?? []
        let takenToday = model.hasClip(in: track, on: model.today(for: track))

        HStack(spacing: 0) {
            NavigationLink(value: track.id) {
                HStack(spacing: 16) {
                    Color.ink.opacity(0.1)
                        .overlay {
                            if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFill() } else { Mark().padding(18) }
                        }
                        .frame(width: 84, height: 112)
                        .clipped()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.name).font(.heading).lineLimit(2).minimumScaleFactor(0.7)
                        HStack(spacing: 6) {
                            Text("^[\(clips.count) clip](inflect: true)")
                            if track.isShared { Image(systemName: "person.2.fill").accessibilityLabel("Shared") }
                        }
                        .font(.small)
                        .foregroundStyle(Color.softInk)
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.ink)
                .multilineTextAlignment(.leading)
            }
            .buttonStyle(.tile)

            Button { model.camera = track } label: {
                Group {
                    if takenToday {
                        Rectangle().fill(Color.frameRed)
                            .overlay { Image(systemName: "checkmark").font(.system(size: 22, weight: .black)).foregroundStyle(Color.chalk) }
                    } else {
                        Lens()
                            .overlay { Circle().strokeBorder(Color.ink, lineWidth: 2) }
                    }
                }
                .frame(width: 56, height: 56)
                .padding(.horizontal, 20)
                .frame(maxHeight: .infinity)
            }
            .buttonStyle(.tile)
            .accessibilityLabel(takenToday ? "Taken today. Take another of \(track.name)" : "Take today’s clip of \(track.name)")
        }
        .task(id: clips.last?.id) {
            if let last = clips.last { thumbnail = await model.thumbnail(for: last, in: track) }
        }
    }
}
