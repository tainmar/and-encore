import AndEncoreKit
import Photos
import UIKit

/// One album per track in the user's Photos library ("& encore · Rex"), for the extra copies someone can
/// ask for. Older tracks have their only originals here: references are PHAsset local identifiers, which are
/// per-device, so a new phone can't find those again.
struct AlbumStore: ClipStore {
    func save(_ jpeg: Data, clip: UUID, track: Track, day: Day, capturedAt: Date) async throws -> String {
        // With access to selected clips only, iOS lets the app add clips but not make albums...
        let access = try await authorize()
        return try await add(jpeg, capturedAt: capturedAt, to: access == .limited ? nil : album(for: track))
    }

    // MARK: Extra copies

    /// Where iOS lets the app put copies. An album takes access to the whole library; adding a clip to the
    /// library doesn't.
    enum CopyPlace { case album, library }

    static var copyPlace: CopyPlace? {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: .album
        case .limited: .library
        default: PHPhotoLibrary.authorizationStatus(for: .addOnly) == .authorized ? .library : nil
        }
    }

    /// iOS asks each question once, and answers for the person after that. Importing clips asks the first one
    /// too, so it may have been refused long before anyone wanted an album. Then the smaller one is left.
    static func askForCopies() async -> CopyPlace? {
        if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
            _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        } else if copyPlace == nil {
            _ = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        return copyPlace
    }

    func copy(_ jpeg: Data, of track: Track, capturedAt: Date) async throws {
        guard let place = await Self.askForCopies() else { throw ClipStoreError.notAuthorized("your photo library") }
        _ = try await add(jpeg, capturedAt: capturedAt, to: place == .album ? album(for: track) : nil)
    }

    private func add(_ jpeg: Data, capturedAt: Date, to album: PHAssetCollection?) async throws -> String {
        let created = Identifier()

        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .clip, data: jpeg, options: nil)
            request.creationDate = capturedAt
            created.value = request.placeholderForCreatedAsset?.localIdentifier
            if let album, let placeholder = request.placeholderForCreatedAsset {
                PHAssetCollectionChangeRequest(for: album)?.addAssets([placeholder] as NSArray)
            }
        }

        guard let identifier = created.value else { throw ClipStoreError.notFound }
        return identifier
    }

    func load(_ reference: String) async throws -> Data {
        let access = try await authorize()
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [reference], options: nil).firstObject else {
            // It may just be one of the clips the person didn't select...
            throw access == .limited ? ClipStoreError.notAuthorized("all your clips") : .notFound
        }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.version = .current

        return try await withCheckedThrowingContinuation { continuation in
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                if let data { continuation.resume(returning: data) } else { continuation.resume(throwing: ClipStoreError.unreachable("Clips")) }
            }
        }
    }

    func delete(_ reference: String) async throws {
        _ = try await authorize()
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [reference], options: nil)
        guard assets.count > 0 else { return }
        do {
            try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets(assets) }
        } catch let error as PHPhotosError where error.code == .userCancelled {
            throw CancellationError()
        }
    }

    private func authorize() async throws -> PHAuthorizationStatus {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            throw ClipStoreError.notAuthorized("your photo library")
        }
        return status
    }

    private func album(for track: Track) async throws -> PHAssetCollection {
        let title = "& encore · \(track.name)"
        if let existing = album(named: title) { return existing }
        // Albums made under the app's old name are renamed, so a track never ends up with two...
        if let old = album(named: "and-encore · \(track.name)") {
            try await PHPhotoLibrary.shared().performChanges { PHAssetCollectionChangeRequest(for: old)?.title = title }
            return old
        }

        let created = Identifier()
        try await PHPhotoLibrary.shared().performChanges {
            created.value = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                .placeholderForCreatedAssetCollection.localIdentifier
        }
        guard let identifier = created.value,
              let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [identifier], options: nil).firstObject
        else { throw ClipStoreError.notFound }
        return album
    }

    private func album(named title: String) -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", title)
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: options).firstObject
    }
}

/// Carries the placeholder's identifier out of `performChanges`, whose block may run on another
/// thread: a captured `var` can't be mutated there. ClipKit runs the block once, before returning.
private final class Identifier: @unchecked Sendable {
    var value: String?
}
