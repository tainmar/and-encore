import AndEncoreKit
import SwiftUI

struct TrackEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var track: Track
    @State private var confirmDelete = false
    @State private var isSaving = false
    @State private var latest: UIImage?
    @State private var isCustomizing = false
    @State private var copiesToAlbum = false
    @State private var copyPlace = AlbumStore.copyPlace
    @State private var isPhotosAccessOff = false

    private var saved: Track? { model.tracks.first { $0.id == track.id } }
    private var isNew: Bool { saved == nil }

    /// Only the server's copies can follow a track to another storage, and clips kept on the phone's
    /// side have none. Sharing uploads them first.
    private var isStorageFixed: Bool {
        guard let saved else { return false }
        return saved.isShared || (saved.storage != .andEncoreCloud && model.hasStoredClips(in: saved))
    }

    var body: some View {
        NavigationStack {
            List {
                if !track.isOwner, let owner = track.owner {
                    Section {
                        Text("\(owner.displayName) owns this track. Your reminder and alerts below are yours alone.")
                            .foregroundStyle(.secondary)
                    }
                }

                if track.isOwner {
                    Section {
                        TextField("Name", text: $track.name).font(.heading)
                        Picker("Who", selection: $track.subject) {
                            Text("Person").tag(Subject.person)
                            Text("Pet").tag(Subject.pet)
                            Text("Something else").tag(Subject.other)
                        }
                        .onChange(of: track.subject) { _, subject in
                            if isNew { track.guides = subject == .pet ? .pet : .default }
                        }
                    }
                }

                if isNew && !isCustomizing {
                    Section {
                        Button("Customize") { withAnimation { isCustomizing = true } }
                    } footer: {
                        Text("\(track.reminder.text). Clips in your iCloud. You can change both now or later.")
                    }
                } else {
                    settings
                }

                if !isNew && track.isOwner {
                    Section {
                        GuidesEditor(guides: $track.guides, sample: latest)
                    } header: {
                        Text("Line up faces")
                    } footer: {
                        Text("Drag the lines to where the eyes and mouth usually are. The camera shows them, to take every clip the same way.")
                    }
                }

                if !isNew && track.isOwner {
                    Section {
                        Button("Delete track", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .paperList()
            .navigationTitle(isNew ? "New track" : track.isOwner ? track.name : "Your settings")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        isSaving = true
                        Task {
                            if await model.save(track) {
                                model.setAlbumCopies(copiesToAlbum, for: track)
                                dismiss()
                            }
                            isSaving = false
                        }
                    }
                    .disabled(isSaving || (track.isOwner && track.name.trimmingCharacters(in: .whitespaces).isEmpty))
                }
            }
            .onAppear { copiesToAlbum = model.copiesToAlbum(track) && copyPlace != nil }
            .alert("Photos access is off", isPresented: $isPhotosAccessOff) {
                Button("Open Settings", action: openSettings)
                Button("Not now", role: .cancel) {}
            } message: {
                Text("In Settings, tap Clips. Full Access lets & encore make an album. Add Photos Only saves your clips without one.")
            }
            .task {
                if let last = model.clips[track.id]?.last { latest = await model.frame(for: last, in: track) }
            }
            .confirmationDialog("Delete \(track.name)?", isPresented: $confirmDelete) {
                Button("Delete track", role: .destructive) {
                    Task {
                        await model.delete(track)
                        dismiss()
                    }
                }
            } message: {
                Text(track.isShared
                     ? "It disappears for everyone on it. You can restore it from Settings › Recently deleted for 7 days."
                     : "You can restore it from Settings › Recently deleted for 7 days. Clips saved to Apple Photos, iCloud or Drive stay there either way.")
            }
        }
    }

    @ViewBuilder
    private var settings: some View {
        Section("Reminder") {
            BlockPicker("Remind me", selection: $track.reminder.mode, [(.random, "Random time"), (.fixed, "Same time"), (.off, "Off")])
                .onChange(of: track.reminder.mode) { track.reminder.fillInTimes() }

            switch track.reminder.mode {
            case .off:
                EmptyView()
            case .fixed:
                TimeField(title: "At", value: $track.reminder.at)
            case .random:
                TimeField(title: "Between", value: $track.reminder.from)
                TimeField(title: "And", value: $track.reminder.until)
            }

            if track.reminder.mode != .off {
                WeekdayPicker(weekdays: $track.reminder.weekdays)
            }
        }

        if track.isShared {
            Section {
                Toggle("Alert me when someone adds a clip", isOn: $track.notifyNewClips)
            } footer: {
                Text("Either way, once anyone on the track takes today's clip, your reminder for today is skipped.")
            }
        }

        if track.isOwner {
            Section {
                Picker("Keep clips in", selection: $track.storage) {
                    Text("iCloud").tag(StorageKind.icloud)
                    if saved?.storage == .photos {
                        Text("Apple Photos").tag(StorageKind.photos)
                    }
                    if Config.googleClientID != nil || track.storage == .googleDrive {
                        Text("Google Drive").tag(StorageKind.googleDrive)
                    }
                    Text("& encore Cloud").tag(StorageKind.andEncoreCloud)
                }
                .disabled(isStorageFixed)
            } footer: {
                Text(storageFooter)
            }
        }

        if track.storage != .photos {
            Section {
                Toggle("Also save to Apple Photos", isOn: Binding(get: { copiesToAlbum }, set: setCopiesToAlbum))
            } footer: {
                if copiesToAlbum && copyPlace == .library {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Clips you take on this iPhone also go to your library, without an album. An album needs Full Access to Clips.")
                        Button("Open Settings", action: openSettings).font(.strong).underline()
                    }
                } else {
                    Text("Clips you take on this iPhone also go to an album named after the track. Deleting them there changes nothing here.")
                }
            }
        }
    }

    /// iOS asks for access here, when the reason is on screen, and not at the next clip.
    private func setCopiesToAlbum(_ isOn: Bool) {
        copiesToAlbum = isOn
        guard isOn else { return }
        Task {
            copyPlace = await AlbumStore.askForCopies()
            if copyPlace == nil {
                copiesToAlbum = false
                isPhotosAccessOff = true
            }
        }
    }

    /// iOS restarts the app when its access changes, which closes this screen. So the choice is kept first.
    private func openSettings() {
        if !isNew { model.setAlbumCopies(true, for: track) }
        UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
    }

    private var storageFooter: String {
        if track.isShared { return "Shared tracks stay on & encore's servers." }
        let place = switch track.storage {
        case .icloud: "In your private iCloud. They follow you to a new iPhone."
        case .photos: "In an album in Apple Photos, where a new iPhone can't find them again."
        case .googleDrive: "In an & encore folder in your Drive."
        case .andEncoreCloud: "On & encore's servers. Needed to share with family."
        }
        if isStorageFixed && track.storage == .photos { return "\(place) You can move them to iCloud from the track's screen." }
        return isStorageFixed ? "\(place) This can't change once the track has clips, unless you share it." : place
    }
}

private struct TimeField: View {
    let title: String
    @Binding var value: String?

    var body: some View {
        DatePicker(title, selection: Binding(
            get: { Self.date(from: value ?? "") },
            set: { value = Self.string(from: $0) }
        ), displayedComponents: .hourAndMinute)
    }

    private static func date(from hhmm: String) -> Date {
        let minutes = ReminderPlanner.parseMinutes(hhmm) ?? 9 * 60
        return Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
    }

    private static func string(from date: Date) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 9, parts.minute ?? 0)
    }
}

private struct WeekdayPicker: View {
    @Binding var weekdays: [Int]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(1...7, id: \.self) { day in
                let isOn = weekdays.isEmpty || weekdays.contains(day)
                Button { toggle(day) } label: {
                    Text(Calendar.current.veryShortStandaloneWeekdaySymbols[day % 7])
                        .font(.strong)
                        .foregroundStyle(isOn ? Color.chalk : .ink)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(isOn ? Color.frameRed : .clear)
                        .overlay { Rectangle().strokeBorder(isOn ? Color.frameRed : .ink, lineWidth: 2) }
                }
                .buttonStyle(.tile)
                .accessibilityLabel(Calendar.current.standaloneWeekdaySymbols[day % 7])
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }

    private func toggle(_ day: Int) {
        var selected = Set(weekdays.isEmpty ? Array(1...7) : weekdays)
        if selected.contains(day) { selected.remove(day) } else { selected.insert(day) }
        weekdays = selected.count == 7 ? [] : selected.sorted()
    }
}
