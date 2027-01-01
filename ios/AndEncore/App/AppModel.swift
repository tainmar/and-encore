import AndEncoreKit
import Observation
import UIKit
import UserNotifications

@MainActor
@Observable
final class AppModel {
    private(set) var isSignedIn: Bool
    private(set) var user: User?
    private(set) var tracks: [Track] = []
    private(set) var clips: [UUID: [Clip]] = [:]
    private(set) var isSyncing = false
    /// Until the first answer from the server, an empty list means nothing.
    private(set) var hasLoaded = false
    private(set) var isUnreachable = false
    /// Clips taken on this phone that haven't reached their storage and the server yet. They are in
    /// `clips` like the others: whoever just took today's clip must not be asked for it again.
    private(set) var waiting: Set<UUID> = []
    var isUploading: Bool { !delivering.isEmpty }
    private(set) var milestones = Milestones.load()
    /// Nil until iOS has answered.
    private(set) var reminderPermission: UNAuthorizationStatus?
    /// The track whose camera is open.
    var camera: Track?
    /// Another track, picked on that camera.
    var cameraChoice: Track?
    /// A clip from the Lock Screen that only the person can say the track of. One at a time.
    var unsorted: LooseClip?
    /// People on each shared track, loaded when a shared track is opened.
    private(set) var members: [UUID: [Member]] = [:]
    private(set) var recentlyDeleted = RecentlyDeleted()
    /// An invite opened from a link, waiting for the user to sign in, then accept or dismiss it.
    var pendingInvite: InviteCode?
    /// Agents asking for clips that only this phone can reach, or being sent them.
    private(set) var exportRequests: [ExportRequest] = []
    private(set) var isSendingCopies = false
    /// The request on screen. A new one opens by itself, once.
    var reviewedRequest: ExportRequest?
    var lastError: String?

    let api: APIClient
    private let outbox = Outbox()
    /// Clips that wait to be put in a track. See `sortLooseClips`.
    private let loose = LooseClips(in: .applicationSupportDirectory.appending(path: "loose"))
    private var isSorting = false
    private var delivering: Set<UUID> = []
    /// Clips that left the outbox since the app started, for a sync whose lists are older than that.
    private var settled: Set<UUID> = []
    private var movingToICloud: Set<UUID> = []
    private var announcedRequests: Set<UUID> = []
    private var cameraAfterSync: CameraRequest?

    init() {
        var token = Keychain.get("api.token")
        #if DEBUG
        // For the UI tests, which can't get past Sign in with Apple and share one simulator.
        token = ProcessInfo.processInfo.environment["AND_ENCORE_TOKEN"] ?? token
        if ProcessInfo.processInfo.arguments.contains("-fresh") { milestones = Milestones() }
        #endif
        api = APIClient(baseURL: Config.apiURL, token: token)
        isSignedIn = token != nil
    }

    // MARK: Session

    func signIn(identityToken: String, name: String?) async {
        await run {
            let session = try await api.signInWithApple(
                identityToken: identityToken, name: name, deviceName: UIDevice.current.name
            )
            api.token = session.token
            Keychain.set(session.token, for: "api.token")
            user = session.user
            isSignedIn = true
            UIApplication.shared.registerForRemoteNotifications()
            await sync()
        }
    }

    func signOut() async {
        try? await api.signOut()
        forgetSession()
    }

    func deleteAccount() async {
        await run {
            try await api.deleteAccount()
            for track in tracks { await LocalCache.shared.removeAll(track: track.id) }
            await outbox.removeAll()
            loose.removeAll()
            remember { $0 = Milestones() }
            forgetSession()
        }
    }

    /// Nothing of this person may stay behind for the next one, reminders and Drive access included.
    private func forgetSession() {
        api.token = nil
        Keychain.set(nil, for: "api.token")
        isSignedIn = false
        user = nil
        tracks = []
        clips = [:]
        members = [:]
        recentlyDeleted = RecentlyDeleted()
        exportRequests = []
        reviewedRequest = nil
        hasLoaded = false
        waiting = []
        camera = nil
        cameraAfterSync = nil
        unsorted = nil
        remember { $0.cameraTracks = nil }
        NotificationScheduler.cancelAll()
        GoogleAuth.shared.disconnect()
    }

    // MARK: Getting started

    /// Someone takes their first clip before they have an account. The track and the clip wait on this
    /// phone, and go up once they sign in. Nil: "later" to the camera, but the track is made anyway, so
    /// that the app opens on the camera button and never on a form.
    func startFirstTrack(with clip: UIImage?, isSelfie: Bool) async {
        let subject = if let clip { await LandmarkDetector.subject(of: clip) } else { Subject.person }
        let first = milestones.firstTrack ?? FirstTrack(subject: subject, isSelfie: isSelfie)
        remember { $0.firstTrack = first }
        if let clip { await capture(clip, for: first.track, source: .camera) }
        await sync()
    }

    private func createFirstTrack() async throws {
        guard let first = milestones.firstTrack else { return }
        do {
            // Sending the same ID twice makes one track, so a lost answer does no harm...
            _ = try await api.createTrack(first.track)
        } catch let error as APIError where PendingCapture.refusedForGood(error.status) {
            // Asking again would block every sync from here on...
            lastError = error.localizedDescription
        }
        remember { $0.firstTrack = nil }
    }

    func declineSecondTrack() {
        remember { $0.declinedSecondTrack = true }
    }

    private func remember(_ change: (inout Milestones) -> Void) {
        change(&milestones)
        milestones.save()
    }

    // MARK: Reminders

    /// Someone who signed in without going through the first run, on a new phone or from an invite.
    var needsReminderExplanation: Bool {
        reminderPermission == .notDetermined && !milestones.explainedReminders
            && tracks.contains { $0.reminder.mode != .off || $0.isShared }
    }

    var remindersAreAllowed: Bool {
        [.authorized, .provisional, .ephemeral].contains(reminderPermission)
    }

    /// Asked for once the app has said what reminders are for.
    func allowReminders() async {
        await NotificationScheduler.askPermission()
        await skipReminders()
        await rescheduleReminders()
    }

    func skipReminders() async {
        remember { $0.explainedReminders = true }
        await checkReminderPermission()
    }

    /// It can change in Settings at any time.
    func checkReminderPermission() async {
        reminderPermission = await NotificationScheduler.permission()
    }

    // MARK: Camera from outside the app

    /// What the shortcuts, the Lock Screen and the camera itself offer. Until the server has answered, the
    /// tracks from last time.
    var cameraTracks: [CameraTrack] {
        guard isSignedIn else { return [] }
        guard hasLoaded else { return milestones.cameraTracks ?? [] }
        return tracks.map { CameraTrack($0, lastDay: clips[$0.id]?.last?.filmedOn) }
    }

    /// From a reminder or a shortcut on the app's icon. On a cold start, the tracks from last time do.
    func openCamera(for id: UUID) {
        guard let track = track(id) else { return cameraAfterSync = .track(id) }
        // Reopening it would lose a clip that was just taken...
        guard camera == nil else { return cameraChoice = track }
        Task {
            // SwiftUI would keep the camera back until every open sheet is closed...
            await UIApplication.shared.closeSheets()
            camera = track
        }
    }

    /// From a button that doesn't name a track. A camera that is open already will do.
    func openSuggestedCamera() {
        guard camera == nil, isSignedIn else { return }
        if let track = cameraTracks.suggested(at: .now) {
            openCamera(for: track.id)
        } else if !hasLoaded {
            cameraAfterSync = .suggested
        }
    }

    /// Whenever a track comes, goes or changes, or gets a clip.
    func offerCameras() {
        let tracks = cameraTracks
        if tracks != milestones.cameraTracks { remember { $0.cameraTracks = tracks } }
        CameraShortcuts.offer(tracks)
    }

    func chooseCamera(for id: UUID) {
        cameraChoice = track(id)
    }

    private func track(_ id: UUID) -> Track? {
        tracks.first { $0.id == id } ?? cameraTracks.first { $0.id == id }?.track
    }

    /// Takes over what the locked camera left. They are copied before iOS may delete them.
    func collectLockScreenClips() async {
        for clip in await LockScreenClips.collect(into: loose) { cancelReminder(for: clip) }
        await sortLooseClips()
    }

    /// iOS would still ask for a clip that was just taken.
    private func cancelReminder(for clip: LooseClip) {
        guard let track = cameraTracks.first(where: { $0.id == clip.track }) else { return }
        NotificationScheduler.cancel(track: track.id, day: track.day(of: clip.capturedAt))
    }

    /// Puts each in its track, once the server has said which tracks there are. Without a track, or with one
    /// that is gone, the person is asked.
    private func sortLooseClips() async {
        guard isSignedIn, hasLoaded, !tracks.isEmpty, !isSorting else { return }
        isSorting = true
        defer { isSorting = false }
        var unknown: LooseClip?
        for clip in loose.all() {
            let known = clip.track.map { id in tracks.first { $0.id == id } } ?? (tracks.count == 1 ? tracks.first : nil)
            if let known { await put(clip, in: known) } else { unknown = unknown ?? clip }
        }
        unsorted = unknown
    }

    private func put(_ clip: LooseClip, in track: Track) async {
        guard let image = image(of: clip) else { return }
        // It leaves only once the outbox has it. The same ID keeps a second try from adding it twice...
        if await capture(image, for: track, source: .camera, capturedAt: clip.capturedAt, id: clip.id) { try? loose.remove(clip.id) }
    }

    func image(of clip: LooseClip) -> UIImage? {
        (try? loose.jpeg(of: clip.id)).flatMap(UIImage.init(data:))
    }

    /// Nil for "delete it".
    func sort(_ clip: LooseClip, into track: Track?) async {
        if let track { await put(clip, in: track) } else { try? loose.remove(clip.id) }
        await sortLooseClips()
    }

    // MARK: Sync

    func sync() async {
        guard isSignedIn, !isSyncing else { return }
        isSyncing = true
        isUnreachable = false
        defer { isSyncing = false }

        let done: Void? = await run {
            user = try await api.me()
            try await createFirstTrack()
            let current = try await api.tracks().sorted { $0.position < $1.position }
            // Clips first: a track that appears without them asks for a clip that was already taken...
            for track in current {
                // While the list is on its way, one clip may land and another be taken: hence before and after...
                var unsent = await outbox.all()
                let stored = try await api.allClips(in: track.id)
                unsent += await outbox.all()
                var missing: [UUID: Clip] = [:]
                for pending in unsent where pending.track == track.id {
                    if settled.contains(pending.id) {
                        missing[pending.id] = clips[track.id]?.first { $0.id == pending.id }
                    } else {
                        waiting.insert(pending.id)
                        missing[pending.id] = pending.clip
                    }
                }
                for clip in stored { missing[clip.id] = nil }
                clips[track.id] = Playback.ordered(stored + missing.values)
            }
            tracks = current
            hasLoaded = true
            if !milestones.hasSignedIn { remember { $0.hasSignedIn = true } }
            if let request = cameraAfterSync {
                cameraAfterSync = nil
                if case .track(let id) = request { camera = tracks.first { $0.id == id } } else { openSuggestedCamera() }
            }
            await sortLooseClips()
            await flushOutbox()
            await rescheduleReminders()
            try await loadExportRequests()
        }
        isUnreachable = done == nil && !hasLoaded
        // Last, so an import that can't be saved doesn't hold back reminders and requests...
        if done != nil { await run { try await drainInbox() } }
    }

    /// Agent imports for Clips/iCloud/Drive tracks wait on the server until a device moves them
    /// into the track's own storage; only then is the server copy deleted.
    private func drainInbox() async throws {
        while true {
            let waiting = try await api.inbox().data.compactMap { clip in
                tracks.first { $0.id == clip.trackId }.map { (clip, $0) }
            }
            // Clips of a track this phone hasn't loaded yet wait for the next sync...
            guard !waiting.isEmpty else { return }

            for (clip, track) in waiting {
                guard let url = clip.downloadUrl else { throw ClipStoreError.notFound }
                let data = try await AndEncoreCloudStore().load(url.absoluteString)
                // First, because it fails on anything but a picture: the server has the only good copy...
                try await LocalCache.shared.store(data, clip: clip.id, track: track.id)
                let reference = try await track.storage.store
                    .save(data, clip: clip.id, track: track, day: clip.filmedOn, capturedAt: clip.capturedAt)
                let moved = try await api.releaseServerCopy(clip: clip.id, track: track.id, deviceRef: reference)
                replace(moved)
                await align(moved, in: track)
            }
        }
    }

    func rescheduleReminders() async {
        var taken = clips.mapValues { Set($0.map(\.filmedOn)) }
        // The ones still on this phone too: before the first sync, `clips` doesn't have them...
        for pending in await outbox.all() { taken[pending.track, default: []].insert(pending.day) }
        // Someone who stops at the sign-in still gets the reminders they just said yes to...
        let current = isSignedIn ? tracks : [milestones.firstTrack?.track].compactMap { $0 }
        await NotificationScheduler.reschedule(tracks: current, takenDays: taken)
    }

    // MARK: Tracks

    /// False when it wasn't saved, so the form keeps what was typed.
    func save(_ track: Track) async -> Bool {
        let before = tracks.first { $0.id == track.id }?.reminder
        let done: Void? = await run {
            let saved = tracks.contains(where: { $0.id == track.id })
                ? try await api.updateTrack(track)
                : try await api.createTrack(track)
            if let index = tracks.firstIndex(where: { $0.id == saved.id }) {
                tracks[index] = saved
            } else {
                tracks.append(saved)
                clips[saved.id] = []
            }
            // Not on every save: renaming a track is no moment for iOS to bring up notifications...
            if saved.reminder.mode != .off && saved.reminder != before {
                await NotificationScheduler.askPermission()
                await checkReminderPermission()
            }
            await rescheduleReminders()
        }
        return done != nil
    }

    func delete(_ track: Track) async {
        await run {
            try await api.deleteTrack(track.id)
            await forget(track)
        }
    }

    private func forget(_ track: Track) async {
        tracks.removeAll { $0.id == track.id }
        clips[track.id] = nil
        members[track.id] = nil
        await LocalCache.shared.removeAll(track: track.id)
        await rescheduleReminders()
    }

    // MARK: Recently Deleted

    func loadRecentlyDeleted() async {
        await run { recentlyDeleted = try await api.recentlyDeleted() }
    }

    func restore(_ deleted: DeletedTrack) async {
        await run {
            _ = try await api.restoreTrack(deleted.id)
            await sync()
            recentlyDeleted.tracks.removeAll { $0.id == deleted.id }
        }
    }

    func restore(_ deleted: DeletedClip) async {
        await run {
            replace(try await api.restoreClip(deleted.clip.id, track: deleted.clip.trackId))
            recentlyDeleted.clips.removeAll { $0.id == deleted.id }
        }
    }

    func erase(_ deleted: DeletedTrack) async {
        await run {
            try await api.deleteTrack(deleted.id, permanently: true)
            recentlyDeleted.tracks.removeAll { $0.id == deleted.id }
        }
    }

    func erase(_ deleted: DeletedClip) async {
        await run {
            try await api.deleteClip(deleted.clip.id, track: deleted.clip.trackId, permanently: true)
            recentlyDeleted.clips.removeAll { $0.id == deleted.id }
        }
    }

    func emptyRecentlyDeleted() async {
        await run {
            try await api.emptyRecentlyDeleted()
            recentlyDeleted = RecentlyDeleted()
        }
    }

    // MARK: Sharing

    func loadMembers(of track: Track) async {
        await run { members[track.id] = try await api.members(of: track.id) }
    }

    /// The name to credit a clip to on a shared track, if it wasn't the signed-in user.
    func uploaderName(of clip: Clip, in track: Track) -> String? {
        guard track.isShared, let uploader = clip.uploadedBy, uploader != user?.id else { return nil }
        return members[track.id]?.first { $0.user.id == uploader }?.user.displayName
    }

    func canDelete(_ clip: Clip, in track: Track) -> Bool {
        !waiting.contains(clip.id) && (track.isOwner || clip.uploadedBy == user?.id)
    }

    /// Clips that are in the track's storage, which then can't change any more.
    func hasStoredClips(in track: Track) -> Bool {
        clips[track.id]?.contains { !waiting.contains($0.id) } ?? false
    }

    func createInvite(for track: Track, maxUses: Int?) async -> Invite? {
        await run { try await api.createInvite(for: track.id, maxUses: maxUses) }
    }

    func accept(_ code: InviteCode) async -> Track? {
        await run {
            let track = try await api.acceptInvite(code)
            await sync()
            return track
        }
    }

    /// Removes someone from a track you own, or takes you off a track you joined.
    func remove(_ member: Member, from track: Track) async {
        guard let membership = member.id else { return }
        await run {
            try await api.removeMember(membership, from: track.id)
            if member.user.id == user?.id {
                await forget(track)
            } else {
                members[track.id]?.removeAll { $0.id == membership }
                await sync()
            }
        }
    }

    /// Shared tracks live on and-encore Cloud. Uploads every clip from the track's current storage,
    /// then switches storage. Running it again resumes: uploaded clips are skipped. Returns how
    /// many clips aren't on this device; unless that is zero, the track stays where it is.
    func moveToCloud(_ track: Track, progress: (Int, Int) -> Void) async -> Int {
        // One on its way to the old storage would be left behind there...
        while isUploading, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        // Clips still in the outbox go straight to the new storage...
        let pending = (clips[track.id] ?? []).filter { !$0.hasBlob && !waiting.contains($0.id) }
        var missing = 0
        await run {
            try await ScreenAwake.during {
                for (index, clip) in pending.enumerated() {
                    progress(index, pending.count)
                    if let jpeg = try await fullSizeJPEG(of: clip, in: track) {
                        replace(try await api.uploadBlob(jpeg, clip: clip.id, track: track.id))
                    } else {
                        missing += 1
                    }
                }
            }
            guard missing == 0 else { return }
            var moved = track
            moved.storage = .andEncoreCloud
            _ = await save(moved)
        }
        return missing
    }

    /// For tracks from when Apple Photos was a storage of its own. The clips are copied, so the album keeps
    /// them, and the track changes over only once iCloud has every one. Running it again resumes. Returns how
    /// many clips aren't on this device; unless that is zero, the track stays where it is.
    func moveToICloud(_ track: Track, progress: (Int, Int) -> Void) async -> Int {
        guard movingToICloud.insert(track.id).inserted else { return 0 }
        var missing = 0
        await run {
            // Nothing may still be on its way to the old storage...
            while isSyncing || !delivering.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
            isSyncing = true
            defer { isSyncing = false }
            try await ScreenAwake.during { missing = try await copyToICloud(track, progress: progress) }
        }
        movingToICloud.remove(track.id)
        await sync()
        return missing
    }

    private func copyToICloud(_ track: Track, progress: (Int, Int) -> Void) async throws -> Int {
        // Imports in the inbox go to the new storage by themselves...
        let stored = try await api.allClips(in: track.id).filter { !$0.hasBlob }
        let store = ICloudStore()
        var places = try await store.places(of: stored.map(\.id))
        var missing = 0
        for (index, clip) in stored.enumerated() where places[clip.id] == nil {
            progress(index, stored.count)
            if let original = try await original(of: clip, in: track) {
                places[clip.id] = try await store
                    .save(original, clip: clip.id, track: track, day: clip.filmedOn, capturedAt: clip.capturedAt)
            } else {
                missing += 1
            }
        }
        guard missing == 0 else { return missing }

        // Clips that wait to upload may already be in Apple Photos: they have to be saved in iCloud instead...
        for var pending in await outbox.all() where pending.track == track.id && pending.deviceRef != nil {
            pending.deviceRef = nil
            try await outbox.update(pending)
        }
        try await api.moveTrack(track.id, to: .icloud, places: places)

        if let index = tracks.firstIndex(where: { $0.id == track.id }) { tracks[index].storage = .icloud }
        clips[track.id] = clips[track.id]?.map { clip in
            var moved = clip
            moved.deviceRef = places[clip.id]
            return moved
        }
        // They were in an album until now, and people may count on that...
        setAlbumCopies(true, for: track)
        return 0
    }

    private func fullSizeJPEG(of clip: Clip, in track: Track) async throws -> Data? {
        try await original(of: clip, in: track).flatMap(UIImage.init(data:))?.jpegData(compressionQuality: 0.9)
    }

    /// The smaller playback copy stands in only for an original that is gone for good. Any other
    /// failure throws: a network hiccup must not swap an original for a reduced copy.
    private func original(of clip: Clip, in track: Track) async throws -> Data? {
        if let reference = clip.deviceRef {
            do {
                let data = try await track.storage.store.load(reference)
                if UIImage(data: data) != nil { return data }
            } catch ClipStoreError.notFound {}
        }
        return await LocalCache.shared.image(clip: clip.id, track: track.id)?.jpegData(compressionQuality: 0.9)
    }

    // MARK: Copies in Apple Photos

    func copiesToAlbum(_ track: Track) -> Bool {
        track.storage != .photos && milestones.albumCopies?.contains(track.id) == true
    }

    func setAlbumCopies(_ isOn: Bool, for track: Track) {
        guard isOn != (milestones.albumCopies?.contains(track.id) == true) else { return }
        remember {
            var tracks = $0.albumCopies ?? []
            if isOn { tracks.insert(track.id) } else { tracks.remove(track.id) }
            $0.albumCopies = tracks
        }
    }

    /// An extra for the person to keep or delete. The app never reads it back, so losing it loses nothing.
    private func copyToAlbum(_ jpeg: Data, of pending: PendingCapture, in track: Track) async {
        do {
            try await AlbumStore().copy(jpeg, of: track, capturedAt: pending.capturedAt)
        } catch ClipStoreError.notAuthorized {
            // Said once, not at every clip...
            setAlbumCopies(false, for: track)
            lastError = "Your clip is safe, but saving to Apple Photos is no longer allowed. This track has stopped making copies there."
        } catch {
            lastError = "Your clip is safe, but it wasn't copied to Apple Photos. \(error.localizedDescription)"
        }
    }

    // MARK: Clip requests from agents

    private func loadExportRequests() async throws {
        exportRequests = try await api.exportRequests()
        if reviewedRequest == nil,
           let new = exportRequests.first(where: { $0.status == .waitingForApproval && !announcedRequests.contains($0.id) }) {
            announcedRequests.insert(new.id)
            reviewedRequest = new
        }
        // Also picks up what an earlier run left unsent...
        Task { await sendCopies() }
    }

    func approve(_ request: ExportRequest) async {
        await run {
            _ = try await api.approveExport(request.id)
            try await loadExportRequests()
        }
    }

    func decline(_ request: ExportRequest) async {
        await run {
            try await api.declineExport(request.id)
            exportRequests.removeAll { $0.id == request.id }
        }
    }

    /// Sends what every approved request still waits for, one request at a time.
    private func sendCopies() async {
        guard !isSendingCopies else { return }
        isSendingCopies = true
        defer { isSendingCopies = false }

        var tried: Set<UUID> = []
        while let request = exportRequests.first(where: { $0.status == .copying && !tried.contains($0.id) }) {
            tried.insert(request.id)
            await run {
                try await ScreenAwake.during { try await sendCopies(for: request) }
                exportRequests = try await api.exportRequests()
            }
        }
    }

    /// A clip that can't be sent goes to the back of the line, so it never blocks the others. After
    /// a few rounds the rest waits for the next sync.
    private func sendCopies(for request: ExportRequest) async throws {
        guard let track = tracks.first(where: { $0.id == request.trackId }) else { return }
        var waiting = request.waitingClipIds
        for pause in [2, 4, 8, 16, 0] {
            var failed: [UUID] = []
            var failure: Error?
            for (position, id) in waiting.enumerated() {
                // Gone from the list: declined on this phone, or signed out...
                guard exportRequests.contains(where: { $0.id == request.id }) else { return }
                guard let clip = clips[track.id]?.first(where: { $0.id == id }) else { continue }
                do {
                    let isSent = try await sendCopy(of: clip, in: track, to: request.id)
                    update(request.id) { if isSent { $0.ready += 1 } else { $0.missing += 1 } }
                } catch let error as APIError where error.isUnauthorized {
                    throw error
                } catch let error as APIError where error.status == 404 {
                    continue // The clip was deleted meanwhile.
                } catch let error as APIError where error.status == 410 {
                    return // The request expired, or was stopped on another phone.
                } catch let error as URLError {
                    failed += waiting[position...]
                    failure = error
                    break
                } catch {
                    failed.append(id)
                    failure = error
                }
            }
            guard let failure else { return }
            if pause == 0 { throw failure }
            waiting = failed
            try await Task.sleep(for: .seconds(pause))
        }
    }

    /// False when the original is gone for good and there is nothing to send.
    private func sendCopy(of clip: Clip, in track: Track, to request: UUID) async throws -> Bool {
        // Drawn again as a plain JPEG: no location or other metadata leaves the phone...
        guard let jpeg = try await loadFrame(clip, in: track)?.jpegData(compressionQuality: 0.85) else {
            try await api.reportMissing(clip.id, in: request)
            return false
        }
        try await api.sendCopy(jpeg, of: clip.id, to: request)
        return true
    }

    private func update(_ request: UUID, _ change: (inout ExportRequest) -> Void) {
        guard let index = exportRequests.firstIndex(where: { $0.id == request }) else { return }
        change(&exportRequests[index])
    }

    // MARK: Push

    func didRegisterForPush(deviceToken: Data) async {
        guard isSignedIn else { return }
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
        try? await api.registerPush(deviceToken: deviceToken, sandbox: sandbox)
    }

    /// Someone else on a shared track took today's clip: today's reminder is moot ("whoever is
    /// with them" already did it). Then pull the new clip in.
    func handle(_ event: PushEvent) async {
        switch event {
        case .clipAdded(let trackID, let day):
            if let track = tracks.first(where: { $0.id == trackID }), day == today(for: track) {
                NotificationScheduler.cancel(track: trackID, day: day)
            }
        case .memberJoined(let trackID):
            members[trackID] = nil
        case .exportRequested:
            break
        }
        await sync()
    }

    // MARK: Clips

    func hasClip(in track: Track, on day: Day) -> Bool {
        clips[track.id]?.contains { $0.filmedOn == day } ?? false
    }

    func today(for track: Track) -> Day {
        Day(Date(), in: track.timeZone)
    }

    /// Adds a clip to its day (never replaces one). The full-resolution JPEG goes to the outbox on
    /// disk before anything else, so no failure after this point loses the picture: storing it in the
    /// track's storage and recording it on the server are each retried until they succeed (the
    /// client-generated ID makes retries idempotent). Only a definitive server refusal drops it.
    /// True once it is on disk. A clip from the camera goes up after that, on its own: on a slow connection
    /// it takes minutes, and nobody should have to wait for it.
    @discardableResult
    func capture(_ image: UIImage, for track: Track, source: ClipSource, capturedAt: Date = Date(), id: UUID = UUID()) async -> Bool {
        guard let jpeg = image.jpegData(compressionQuality: 0.9) else { return false }
        let current = tracks.first { $0.id == track.id }
        // The camera opened before the server had answered, on what was known of the track last time...
        if isSignedIn && current == nil {
            return await keepForLater(jpeg, LooseClip(id: id, track: track.id, capturedAt: capturedAt))
        }
        let track = current ?? track
        let day = Day(capturedAt, in: track.timeZone)
        let pending = PendingCapture(id: id, track: track.id, day: day, capturedAt: capturedAt, source: source)
        do {
            try await outbox.add(pending, jpeg: jpeg)
            try await LocalCache.shared.store(jpeg, clip: pending.id, track: track.id)
        } catch {
            lastError = error.localizedDescription
            return false
        }
        waiting.insert(pending.id)
        replace(pending.clip)
        NotificationScheduler.cancel(track: track.id, day: day)
        guard source == .camera else {
            // Many can come at once, so they go up one by one...
            await deliver(pending.id, to: track, isNew: true)
            return true
        }
        // The ones picked from the library are in Apple Photos already...
        if copiesToAlbum(track) { Task { await copyToAlbum(jpeg, of: pending, in: track) } }
        Task { await upload(pending.id, to: track) }
        return true
    }

    /// A connection that drops is often back in a moment. After that, the next sync tries again.
    private func upload(_ id: UUID, to track: Track) async {
        await deliver(id, to: track, isNew: true)
        for pause in [5, 30] {
            guard isSignedIn, waiting.contains(id) else { return }
            try? await Task.sleep(for: .seconds(pause))
            // Its storage may have changed meanwhile...
            guard waiting.contains(id), let current = tracks.first(where: { $0.id == track.id }) else { return }
            await deliver(id, to: current, isNew: false)
        }
    }

    private func settle(_ id: UUID) {
        settled.insert(id)
        waiting.remove(id)
    }

    private func keepForLater(_ jpeg: Data, _ clip: LooseClip) async -> Bool {
        do {
            try loose.add(clip, jpeg: jpeg)
        } catch {
            lastError = error.localizedDescription
            return false
        }
        cancelReminder(for: clip)
        await sortLooseClips()
        return true
    }

    /// The one taken before signing in.
    func firstClip() async -> UIImage? {
        guard let first = milestones.firstTrack,
              let pending = await outbox.all().last(where: { $0.track == first.id })
        else { return nil }
        return await LocalCache.shared.image(clip: pending.id, track: pending.track)
    }

    private func flushOutbox() async {
        for pending in await outbox.all() {
            if let track = tracks.first(where: { $0.id == pending.track }) {
                await deliver(pending.id, to: track, isNew: false)
            } else if pending.queuedAt < Date().addingTimeInterval(-30 * 86_400) {
                // The track may be in Recently Deleted and come back, so this waits well past that window...
                await outbox.remove(pending.id)
                waiting.remove(pending.id)
            }
        }
    }

    /// One attempt at the remaining steps of a pending capture. Errors are reported only for the
    /// clip just taken; later attempts stay quiet until they succeed or are refused.
    private func deliver(_ id: UUID, to track: Track, isNew: Bool) async {
        // The first clip is taken before there is an account, and before the server knows its track: it
        // would answer 404, which drops the clip...
        guard isSignedIn, milestones.firstTrack?.id != track.id else { return }
        // It goes to the new storage once the move is over...
        guard !movingToICloud.contains(track.id) else { return }
        // A sync can start while the clip just taken is still on its way: one attempt at a time...
        guard delivering.insert(id).inserted else { return }
        defer { delivering.remove(id) }
        let time = BackgroundTime()
        defer { time.end() }
        guard var pending = await outbox.capture(id) else { return }
        let isCloud = track.storage == .andEncoreCloud
        do {
            let jpeg = try await outbox.jpeg(for: id)
            if !isCloud && pending.deviceRef == nil {
                pending.deviceRef = try await track.storage.store
                    .save(jpeg, clip: id, track: track, day: pending.day, capturedAt: pending.capturedAt)
                // Saved before the upload, so a retry never puts a second copy in the person's library...
                try await outbox.update(pending)
            }
            let saved = try await api.createClip(
                id: id, track: track.id, filmedOn: pending.day, capturedAt: pending.capturedAt,
                source: pending.source, jpeg: isCloud ? jpeg : nil, deviceRef: isCloud ? nil : pending.deviceRef
            )
            await outbox.remove(id)
            settle(id)
            replace(saved)
            await align(saved, in: track)
        } catch let error as APIError where error.isUnauthorized {
            forgetSession()
        } catch let error as APIError where error.status == 422 && !isCloud {
            // The track moved to & encore Cloud meanwhile, which wants the picture too. The next try sends it...
        } catch let error as APIError where PendingCapture.refusedForGood(error.status) {
            await outbox.remove(id)
            settle(id)
            clips[track.id]?.removeAll { $0.id == id }
            lastError = error.localizedDescription
        } catch {
            if isNew && !(error is URLError) {
                lastError = "\(error.localizedDescription) The clip is saved on this iPhone. & encore will keep trying."
            }
        }
    }

    private func align(_ clip: Clip, in track: Track) async {
        guard clip.alignment == nil,
              let image = await LocalCache.shared.image(clip: clip.id, track: track.id),
              let alignment = await LandmarkDetector.detect(in: image, subject: track.subject),
              let updated = try? await api.updateAlignment(alignment, clip: clip.id, track: track.id)
        else { return }
        replace(updated)
    }

    /// The original goes first: if that is refused (iOS asks before deleting from Clips), the clip
    /// stays on the track.
    func delete(_ clip: Clip, in track: Track) async {
        await run {
            if let reference = clip.deviceRef, track.storage != .andEncoreCloud {
                try await track.storage.store.delete(reference)
            }
            try await api.deleteClip(clip.id, track: track.id)
            clips[track.id]?.removeAll { $0.id == clip.id }
            await LocalCache.shared.remove(clip: clip.id, track: track.id)
        }
    }

    /// The playback copy of a clip, or nil if it can't be loaded now.
    func frame(for clip: Clip, in track: Track) async -> UIImage? {
        try? await loadFrame(clip, in: track)
    }

    func thumbnail(for clip: Clip, in track: Track) async -> UIImage? {
        if let ready = await LocalCache.shared.thumbnail(clip: clip.id, track: track.id) { return ready }
        _ = await frame(for: clip, in: track)
        return await LocalCache.shared.thumbnail(clip: clip.id, track: track.id)
    }

    /// Fetched from the track's storage on first use. Nil when the original is gone for good; throws
    /// when it just can't be reached right now, so being offline never makes a clip look lost.
    private func loadFrame(_ clip: Clip, in track: Track) async throws -> UIImage? {
        if let cached = await LocalCache.shared.image(clip: clip.id, track: track.id) { return cached }
        guard let original = try await stored(clip, in: track) else { return nil }
        try await LocalCache.shared.store(original, clip: clip.id, track: track.id)
        return await LocalCache.shared.image(clip: clip.id, track: track.id)
    }

    /// The clip as it was taken, to look at up close. Nil and errors as for `loadFrame`.
    func original(for clip: Clip, in track: Track) async throws -> UIImage? {
        if waiting.contains(clip.id), let unsent = try? await outbox.jpeg(for: clip.id) {
            return await LocalCache.decode(unsent)
        }
        do {
            return await LocalCache.decode(try await stored(clip, in: track))
        } catch ClipStoreError.unreachable where track.storage == .andEncoreCloud {
            // The link to it lasts half an hour, and a sync brings a new one...
            await sync()
            guard let renewed = clips[track.id]?.first(where: { $0.id == clip.id }), renewed.downloadUrl != clip.downloadUrl
            else { throw ClipStoreError.unreachable("& encore Cloud") }
            return await LocalCache.decode(try await stored(renewed, in: track))
        }
    }

    private func stored(_ clip: Clip, in track: Track) async throws -> Data? {
        let reference = track.storage == .andEncoreCloud ? clip.downloadUrl?.absoluteString : clip.deviceRef
        guard let reference else { return nil }
        do {
            return try await track.storage.store.load(reference)
        } catch ClipStoreError.notFound {
            return nil
        }
    }

    private func replace(_ clip: Clip) {
        let others = (clips[clip.trackId] ?? []).filter { $0.id != clip.id }
        clips[clip.trackId] = Playback.ordered(others + [clip])
    }

    // MARK: Plumbing

    /// Nil when it failed; the error is then on screen, unless the person cancelled.
    @discardableResult
    func run<T>(_ work: () async throws -> T) async -> T? {
        do {
            return try await work()
        } catch let error as APIError where error.isUnauthorized && isSignedIn {
            forgetSession()
        } catch is CancellationError {
        } catch {
            lastError = error.localizedDescription
        }
        return nil
    }
}
