import AndEncoreKit
import SwiftUI

/// Tracks, and clips on and-encore Cloud, wait here for 7 days before the server erases their images.
struct RecentlyDeletedView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmEmpty = false

    private var bin: RecentlyDeleted { model.recentlyDeleted }

    var body: some View {
        List {
            if !bin.tracks.isEmpty {
                Section("Tracks") {
                    ForEach(bin.tracks) { track in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(track.name)
                                Text("^[\(track.clipsCount) clip](inflect: true) · \(track.purgesAt.daysLeft())")
                                    .font(.tiny).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Restore") { Task { await model.restore(track) } }
                                .buttonStyle(.bordered)
                        }
                        .swipeActions {
                            Button("Delete now", role: .destructive) { Task { await model.erase(track) } }
                        }
                    }
                }
            }

            if !bin.clips.isEmpty {
                Section("Clips") {
                    ForEach(bin.photos) { deleted in
                        HStack(spacing: 12) {
                            AsyncImage(url: deleted.clip.downloadUrl) { image in
                                image.resizable().scaledToFill()
                            } placeholder: {
                                Color.secondary.opacity(0.15)
                            }
                            .frame(width: 48, height: 64)
                            .clipped()

                            VStack(alignment: .leading) {
                                Text(trackName(deleted.clip.trackId))
                                Text("\(deleted.clip.filmedOn.text) · \(deleted.purgesAt.daysLeft())")
                                    .font(.tiny).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Restore") { Task { await model.restore(deleted) } }
                                .buttonStyle(.bordered)
                        }
                        .swipeActions {
                            Button("Delete now", role: .destructive) { Task { await model.erase(deleted) } }
                        }
                    }
                }
            }
        }
        .overlay {
            if bin.tracks.isEmpty && bin.clips.isEmpty {
                ContentUnavailableView("Nothing deleted", systemImage: "trash",
                                       description: Text("Deleted tracks, and clips on & encore Cloud, stay here for 7 days."))
            }
        }
        .paperList()
        .navigationTitle("Recently deleted")
        .toolbar {
            if !bin.tracks.isEmpty || !bin.clips.isEmpty {
                Button("Delete all", role: .destructive) { confirmEmpty = true }
            }
        }
        .confirmationDialog("Delete everything now?", isPresented: $confirmEmpty) {
            Button("Delete all now", role: .destructive) { Task { await model.emptyRecentlyDeleted() } }
        } message: {
            Text("These tracks and clips are erased from & encore's servers right away. This can't be undone.")
        }
        .task { await model.loadRecentlyDeleted() }
        .refreshable { await model.loadRecentlyDeleted() }
    }

    private func trackName(_ id: UUID) -> String {
        model.tracks.first { $0.id == id }?.name ?? "Track"
    }
}
