import AndEncoreKit
import Photos

/// One album per track in the user's Photos library ("& encore · Rex"), for the extra copies someone can ask
/// for. The app never reads them back: what it finds there are per-device identifiers, no use on a new iPhone.
struct AlbumStore {
    /// Where iOS lets the app put copies. An album takes access to the whole library; adding a video to the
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

    func copy(_ video: URL, of track: Track, capturedAt: Date) async throws {
        guard let place = await Self.askForCopies() else { throw ClipStoreError.notAuthorized("your photo library") }
        let album = place == .album ? try await album(for: track) : nil
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .video, fileURL: video, options: nil)
            request.creationDate = capturedAt
            if let album, let placeholder = request.placeholderForCreatedAsset {
                PHAssetCollectionChangeRequest(for: album)?.addAssets([placeholder] as NSArray)
            }
        }
    }

    private func album(for track: Track) async throws -> PHAssetCollection {
        let title = "& encore · \(track.name)"
        if let existing = album(named: title) { return existing }
        try await PHPhotoLibrary.shared().performChanges {
            _ = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
        }
        guard let album = album(named: title) else { throw ClipStoreError.notFound }
        return album
    }

    private func album(named title: String) -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", title)
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: options).firstObject
    }
}
