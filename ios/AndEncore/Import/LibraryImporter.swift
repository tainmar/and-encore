import AndEncoreKit
import AVFoundation
import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A video too long to be a clip, for the person to cut. Kept in a temporary file until then.
struct LongVideo: Identifiable {
    let id = UUID()
    let footage: Footage
    let filmedAt: Date
}

/// Brings in what is already in the person's library, dated by when it was filmed, in the track's zone.
/// A Live Photo is three seconds of video around a photo: its middle becomes a clip by itself, which turns years
/// of photos into a film in one go. Videos of 1 to 2 seconds go in as they are, and longer ones come back to be cut.
enum LibraryImporter {
    @MainActor
    static func add(_ items: [PhotosPickerItem], to track: Track, model: AppModel, progress: (Int) -> Void) async -> (long: [LongVideo], problem: String?) {
        // The picker works without this, but then iOS won't say when something was filmed...
        _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        var known = Set((model.clips[track.id] ?? []).map { $0.capturedAt.timeIntervalSince1970.rounded() })
        var (long, skipped) = ([LongVideo](), 0)

        await ScreenAwake.during {
            for (index, item) in items.enumerated() {
                progress(index)
                let date = libraryDate(of: item)
                // Picking the same one again changes nothing...
                if let date, known.contains(date.timeIntervalSince1970.rounded()) { continue }
                guard let (file, isLive) = await load(item) else {
                    skipped += 1
                    continue
                }
                guard let footage = try? await Footage(file), footage.shape.durationMs >= ClipLength.shortest - ClipLength.slack,
                      let filmedAt = await dateFilmed(date, or: file)
                else {
                    try? FileManager.default.removeItem(at: file)
                    skipped += 1
                    continue
                }
                guard isLive || footage.isClip else {
                    long.append(LongVideo(footage: footage, filmedAt: filmedAt))
                    continue
                }
                let cut = footage.isClip ? nil : Cut.middle(of: footage.duration, length: Double(track.clipMs) / 1000)
                if await add(cut, of: footage, capturedAt: filmedAt, to: track, model: model) {
                    known.insert(filmedAt.timeIntervalSince1970.rounded())
                } else {
                    skipped += 1
                }
                try? FileManager.default.removeItem(at: file)
            }
        }
        let problem = skipped == 0 ? nil :
            "\(skipped) of \(items.count) were not added: they couldn't be opened, are shorter than a second, or don't say when they were filmed."
        return (long, problem)
    }

    /// Nil for all of it. It always becomes a new file, which leaves the place it was filmed behind.
    @MainActor
    static func add(_ cut: Cut?, of footage: Footage, capturedAt: Date, to track: Track, model: AppModel) async -> Bool {
        guard let clip = try? await footage.cut(cut) else { return false }
        defer { try? FileManager.default.removeItem(at: clip.url) }
        return await model.capture(clip.url, for: track, source: .library, capturedAt: capturedAt)
    }

    private static func libraryDate(of item: PhotosPickerItem) -> Date? {
        item.itemIdentifier.flatMap { PHAsset.fetchAssets(withLocalIdentifiers: [$0], options: nil).firstObject?.creationDate }
    }

    private static func dateFilmed(_ known: Date?, or file: URL) async -> Date? {
        if let known { return known }
        return try? await AVURLAsset(url: file).load(.creationDate)?.load(.dateValue)
    }

    /// A copy of its video. From iCloud, that can take a while.
    private static func load(_ item: PhotosPickerItem) async -> (file: URL, isLive: Bool)? {
        NSLog("TRY types %@", "\(item.supportedContentTypes)")
        do {
            let found = try await item.loadTransferable(type: PHLivePhoto.self)
            NSLog("TRY live %@", "\(String(describing: found)) \(found.map { PHAssetResource.assetResources(for: $0) } ?? [])")
        } catch { NSLog("TRY live error %@", "\(error)") }
        // Asked of everything: what a picked item says it can be leaves Live Photos out at times.
        if let photo = try? await item.loadTransferable(type: PHLivePhoto.self) {
            return await video(of: photo).map { ($0, true) }
        }
        return try? await item.loadTransferable(type: Movie.self).map { ($0.file, false) }
    }

    private static func video(of photo: PHLivePhoto) async -> URL? {
        let parts = PHAssetResource.assetResources(for: photo)
        // The edited one, when there is one...
        guard let part = parts.first(where: { $0.type == .fullSizePairedVideo }) ?? parts.first(where: { $0.type == .pairedVideo })
        else { return nil }
        let file = Footage.temporaryFile("mov")
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        do {
            try await PHAssetResourceManager.default().writeData(for: part, toFile: file, options: options)
            return file
        } catch {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
    }

    private struct Movie: Transferable {
        let file: URL

        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(importedContentType: .movie) { received in
                // iOS takes its own file away as soon as this is over...
                let file = Footage.temporaryFile(received.file.pathExtension.lowercased() == "mp4" ? "mp4" : "mov")
                try FileManager.default.copyItem(at: received.file, to: file)
                return Movie(file: file)
            }
        }
    }
}
