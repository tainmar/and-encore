import AndEncoreKit
import Foundation

/// Durable home for a track's pixels. The server only ever sees images for `andEncoreCloud`
/// tracks (and, transiently, agent imports waiting in the inbox).
protocol ClipStore: Sendable {
    /// Saves the image and returns an opaque reference to find it again. Named after the clip ID,
    /// never the day: several clips can share a day.
    func save(_ jpeg: Data, clip: UUID, track: Track, day: Day, capturedAt: Date) async throws -> String
    func load(_ reference: String) async throws -> Data
    /// Succeeds if the image is already gone. Throws `CancellationError` if the person says no.
    func delete(_ reference: String) async throws
}

enum ClipStoreError: LocalizedError {
    case notAuthorized(String)
    case notFound
    case notConfigured(String)
    /// Offline, or the service refused for now. Unlike `notFound`, trying again can work.
    case unreachable(String)

    var errorDescription: String? {
        switch self {
        case .notAuthorized(let what): "& encore needs access to \(what)."
        case .notFound: "That clip is no longer in its storage."
        case .notConfigured(let what): "\(what) isn't configured in this build."
        case .unreachable(let what): "\(what) can't be reached right now."
        }
    }
}

extension StorageKind {
    var store: ClipStore {
        switch self {
        case .photos: AlbumStore()
        case .icloud: ICloudStore()
        case .googleDrive: GoogleDriveStore()
        case .andEncoreCloud: AndEncoreCloudStore()
        }
    }
}

/// Pixels go up with the clip record itself (see `AppModel.capture`), so there is nothing to save
/// separately; loading follows the short-lived signed URL the API returns.
struct AndEncoreCloudStore: ClipStore {
    func save(_ jpeg: Data, clip: UUID, track: Track, day: Day, capturedAt: Date) async throws -> String { "server" }

    func load(_ reference: String) async throws -> Data {
        guard let url = URL(string: reference) else { throw ClipStoreError.notFound }
        let (data, response) = try await URLSession.shared.data(from: url)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 404: throw ClipStoreError.notFound
        default: throw ClipStoreError.unreachable("& encore Cloud") // Most often an expired link.
        }
    }

    func delete(_ reference: String) async throws {}
}
