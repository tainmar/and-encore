import AndEncoreKit
import ImageIO
import Photos
import PhotosUI
import SwiftUI

struct TrackDetailView: View {
    let track: Track
    /// Set when this track is the only one, and its screen the home screen.
    var home: HomeActions?
    @Environment(AppModel.self) private var model
    @State private var editing = false
    @State private var sharing = false
    @State private var picking = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var adding: (done: Int, total: Int)?
    @State private var deleting: Clip?
    @State private var opened: Clip?

    private var clips: [Clip] { model.clips[track.id] ?? [] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if home != nil {
                    HomeHeader { menu }
                    ExportRequestRows()
                }
                Today(track: track, clips: clips, open: open)
                WeekStrip(days: Week.days(clips, today: model.today(for: track)))
                Rule()
                if track.reminder.mode != .off && model.reminderPermission != nil && !model.remindersAreAllowed {
                    RemindersOffRow()
                } else {
                    reminder
                }
                Rule()
                if let adding {
                    ProgressView(value: Double(adding.done), total: Double(adding.total)) {
                        Text("Adding \(adding.done) of \(adding.total)…")
                    }
                    .tint(.frameRed)
                    .padding(16)
                }
                if track.storage == .photos && track.isOwner && model.hasStoredClips(in: track) {
                    MoveToICloudOffer(track: track)
                } else if let home, Playback.dayCount(clips) >= 3, !model.milestones.declinedSecondTrack {
                    SecondTrackOffer(accept: { home.show(.newTrack) }, decline: model.declineSecondTrack)
                }
                if clips.count > 1, let first = clips.first {
                    Text("Since \(first.filmedOn.text)")
                        .font(.strong)
                        .padding(.horizontal, 16)
                        .padding(.top, 24)
                        .padding(.bottom, 12)
                }
                if clips.count > 1 { grid }
            }
            .foregroundStyle(Color.ink)
            .padding(.bottom, 24)
        }
        .background(Color.paper)
        .refreshable { await model.sync() }
        .navigationTitle(home == nil ? track.name : "& encore")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if home == nil { menu } }
        .sheet(isPresented: $editing) { TrackEditorView(track: track) }
        .sheet(isPresented: $sharing) { ShareTrackView(track: track) }
        .fullScreenCover(item: $opened) { clip in ClipViewer(clip: clip, in: track, remove: closeClip) }
        .photosPicker(isPresented: $picking, selection: $picked, maxSelectionCount: 500, matching: .images, photoLibrary: .shared())
        .confirmationDialog("Delete this clip?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { clip in
            Button("Delete clip", role: .destructive) { Task { await model.delete(clip, in: track) } }
        } message: { _ in
            let fate = track.storage == .andEncoreCloud
                ? "You can restore it from Settings › Recently deleted for 7 days."
                : "It is also deleted from where this track keeps its clips. & encore can't bring it back."
            Text(model.copiesToAlbum(track) ? "\(fate) Its copy in Apple Photos stays." : fate)
        }
        .task(id: track.membersCount) {
            if track.isShared { await model.loadMembers(of: track) }
        }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task {
                await LibraryImporter.add(items, to: track, model: model) { done in adding = (done, items.count) }
                adding = nil
            }
        }
    }

    /// The viewer fades in and out by itself: sliding up from the bottom would hide that it can be pulled down.
    private func open(_ clip: Clip) { withoutSliding { opened = clip } }

    private func closeClip() { withoutSliding { opened = nil } }

    private func withoutSliding(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }

    private var menu: some View {
        Menu {
            Section {
                Button("Add old clips", systemImage: "photo.on.rectangle") { picking = true }.disabled(adding != nil)
                Button("Share with family", systemImage: "person.badge.plus") { sharing = true }
                Button("Customize", systemImage: "slider.horizontal.3") { editing = true }
            }
            if let home {
                Section {
                    Button("New track", systemImage: "plus") { home.show(.newTrack) }
                    Button("Join with a code", systemImage: "person.2") { home.show(.join) }
                }
                Section {
                    Button("Settings", systemImage: "gearshape") { home.show(.settings) }
                }
            }
        } label: {
            if home == nil { Image(systemName: "ellipsis") } else { HeaderIcon(systemName: "ellipsis") }
        }
        .accessibilityLabel("More")
    }

    private var reminder: some View {
        Button { editing = true } label: {
            HStack {
                Text(track.reminder.text)
                Spacer()
                Text("Change").underline()
            }
            .font(.small)
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
        }
        .buttonStyle(.tile)
        .accessibilityLabel("\(track.reminder.text). Change")
    }

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 4), spacing: 3) {
            ForEach(clips.reversed()) { clip in
                Button { open(clip) } label: {
                    Thumbnail(clip: clip, track: track).aspectRatio(3 / 4, contentMode: .fit)
                }
                .buttonStyle(.tile)
                .accessibilityLabel(clip.filmedOn.text)
                .contextMenu {
                    if model.waiting.contains(clip.id) {
                        Text("Waiting to upload")
                    }
                    if let uploader = model.uploaderName(of: clip, in: track) {
                        Text("Added by \(uploader)")
                    }
                    if model.canDelete(clip, in: track) {
                        Button("Delete", role: .destructive) { deleting = clip }
                    }
                }
            }
        }
    }
}

/// Today's clip, or the lens to take it, next to three tiles: how many so far, take, play.
private struct Today: View {
    let track: Track
    let clips: [Clip]
    let open: (Clip) -> Void
    @Environment(AppModel.self) private var model

    private var today: Clip? { clips.last.flatMap { $0.filmedOn == model.today(for: track) ? $0 : nil } }

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if let today {
                    Button { open(today) } label: { Thumbnail(clip: today, track: track, isLarge: true) }
                        .buttonStyle(.tile)
                        .accessibilityLabel("Today’s clip")
                } else {
                    lens
                }
            }
            .aspectRatio(3 / 4, contentMode: .fit)
            .containerRelativeFrame(.horizontal, count: 3, span: 2, spacing: 0)

            VStack(spacing: 0) {
                count
                take
                play
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var lens: some View {
        Button { model.camera = track } label: {
            Color.lensBlue
                .overlay {
                    GeometryReader { proxy in
                        Lens().frame(width: proxy.size.width)
                            .position(x: proxy.size.width * 0.62, y: proxy.size.height * 0.36)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    Text("Take today’s\nclip")
                        .font(.heading)
                        .textCase(.lowercase)
                        .foregroundStyle(Color.chalk)
                        .multilineTextAlignment(.leading)
                        .padding(16)
                }
                .clipped()
        }
        .buttonStyle(.tile)
        .accessibilityLabel("Take today’s clip")
    }

    private var count: some View {
        Color.frameRed
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(clips.count, format: .number).font(.poster).lineLimit(1).minimumScaleFactor(0.4)
                    Text(clips.count == 1 ? "clip" : "clips").font(.small)
                }
                .foregroundStyle(Color.chalk)
                .padding(12)
            }
            .accessibilityElement()
            .accessibilityLabel("^[\(clips.count) clip](inflect: true)")
    }

    /// Before today's clip, the big lens is the button and this shows the last one.
    @ViewBuilder
    private var take: some View {
        if today != nil {
            Button { model.camera = track } label: {
                Color.lensBlue
                    .overlay(alignment: .topTrailing) { Lens().frame(width: 52).padding(10) }
                    .overlay(alignment: .bottomLeading) { Text("another").font(.small).foregroundStyle(Color.chalk).padding(12) }
            }
            .buttonStyle(.tile)
            .accessibilityLabel("Take another")
        } else if let last = clips.last {
            Button { open(last) } label: { Thumbnail(clip: last, track: track) }
                .buttonStyle(.tile)
                .accessibilityLabel("Last clip, \(last.filmedOn.text)")
        } else {
            Color.coal.overlay { Mark().padding(24) }
        }
    }

    private var play: some View {
        NavigationLink { PlayerView(track: track) } label: {
            Color.playYellow
                .overlay(alignment: .topTrailing) {
                    Triangle().fill(Color.coal).frame(width: 42, height: 48).padding(12).opacity(clips.count > 1 ? 1 : 0.3)
                }
                .overlay(alignment: .bottomLeading) {
                    Text(clips.count > 1 ? "play" : "from\nclip two").font(.small).foregroundStyle(Color.coal).padding(12)
                }
        }
        .buttonStyle(.tile)
        .disabled(clips.count < 2)
        .accessibilityLabel("Play")
    }
}

private struct WeekStrip: View {
    let days: [Week.Entry]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(days) { entry in
                VStack(spacing: 6) {
                    shape(entry.mark).frame(width: 18, height: 18)
                    Text(letter(entry.day)).font(.tiny)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement()
                .accessibilityLabel(entry.day.text)
                .accessibilityValue(entry.mark == .taken ? "Clip taken" : entry.mark == .open ? "Not yet" : "No clip")
            }
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 8)
    }

    @ViewBuilder
    private func shape(_ mark: Week.Mark) -> some View {
        switch mark {
        case .taken: Rectangle().fill(Color.frameRed)
        case .missed: Rectangle().strokeBorder(Color.ink, lineWidth: 2)
        case .open: Circle().strokeBorder(Color.accentColor, lineWidth: 4)
        case .before: Circle().fill(Color.ink.opacity(0.3)).frame(width: 5, height: 5)
        }
    }

    private func letter(_ day: Day) -> String {
        Calendar.current.veryShortStandaloneWeekdaySymbols[day.isoWeekday % 7]
    }
}

/// Several tracks come up once the habit is there, not before.
private struct SecondTrackOffer: View {
    let accept: () -> Void
    let decline: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Who else is changing?").font(.heading).textCase(.lowercase)
            Text("You can follow a child, a parent or the dog too, each with their own film.").font(.text)
            HStack(spacing: 12) {
                Button("Add someone", action: accept).buttonStyle(.block(.coal, text: .chalk))
                Button("No thanks", action: decline).buttonStyle(.block(.coal.opacity(0.12), text: .coal))
            }
        }
        .foregroundStyle(Color.coal)
        .padding(16)
        .background(Color.playYellow)
    }
}

/// For tracks from when Apple Photos was a storage of its own.
private struct MoveToICloudOffer: View {
    let track: Track
    @Environment(AppModel.self) private var model
    @State private var progress: (done: Int, total: Int)?
    @State private var missing = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Keep these for your next iPhone").font(.heading).textCase(.lowercase)
            Text("This track's clips are in Apple Photos, where a new iPhone can't find them again. In your iCloud, they follow you. The album stays as it is, and new clips still go there too.")
                .font(.text)
            if let progress {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))) {
                    Text("Copying \(progress.done) of \(progress.total)… Keep the app open.")
                }
                .tint(.coal)
            } else {
                Button("Move to iCloud", action: start).buttonStyle(.block(.coal, text: .chalk))
            }
            if missing > 0 {
                Text("^[\(missing) clip](inflect: true) can't be found on this iPhone, so nothing has moved. Try again on the iPhone that took them, or delete them.")
                    .font(.small)
            }
        }
        .foregroundStyle(Color.coal)
        .padding(16)
        .background(Color.playYellow)
    }

    private func start() {
        progress = (0, 0)
        Task {
            missing = await model.moveToICloud(track) { done, total in progress = (done, total) }
            progress = nil
        }
    }
}

private struct Thumbnail: View {
    let clip: Clip
    let track: Track
    /// Too big on screen for the grid's small copy.
    var isLarge = false
    @Environment(AppModel.self) private var model
    @State private var image: UIImage?

    var body: some View {
        Color.ink.opacity(0.12)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .clipped()
            .task(id: clip.id) {
                image = isLarge ? await model.frame(for: clip, in: track) : await model.thumbnail(for: clip, in: track)
            }
            // The grid keeps the state of cells it scrolled past...
            .onDisappear { image = nil }
    }
}

/// Backfills from the user's library, dated by when each clip was taken, in the track's zone. Every
/// picked clip is added, even several from one day; only re-picking the exact same shot
/// (same capture instant) is skipped.
enum LibraryImporter {
    @MainActor
    static func add(_ items: [PhotosPickerItem], to track: Track, model: AppModel, progress: (Int) -> Void) async {
        // The picker works without this, but then ClipKit won't say when a clip was taken...
        _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        var taken = Set((model.clips[track.id] ?? []).map { $0.capturedAt.timeIntervalSince1970.rounded() })
        var skipped = 0

        await ScreenAwake.during {
            for (index, item) in items.enumerated() {
                progress(index)
                let known = libraryDate(of: item)
                if let known, taken.contains(known.timeIntervalSince1970.rounded()) { continue }
                guard let data = try? await item.loadTransferable(type: Data.self),
                      let image = UIImage(data: data),
                      let date = known ?? exifDate(in: data, timeZone: track.timeZone)
                else {
                    skipped += 1
                    continue
                }
                guard taken.insert(date.timeIntervalSince1970.rounded()).inserted else { continue }
                await model.capture(image, for: track, source: .library, capturedAt: date)
            }
        }
        if skipped > 0 {
            model.lastError = "\(skipped) of \(items.count) clips were not added: they couldn't be opened, or don't say when they were taken."
        }
    }

    private static func libraryDate(of item: PhotosPickerItem) -> Date? {
        item.itemIdentifier.flatMap { PHAsset.fetchAssets(withLocalIdentifiers: [$0], options: nil).firstObject?.creationDate }
    }

    private static func exifDate(in data: Data, timeZone: TimeZone) -> Date? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let taken = exif[kCGImagePropertyExifDateTimeOriginal] as? String
        else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: taken)
    }
}
