import AndEncoreKit
import CloudKit
import Foundation

/// The user's private CloudKit database: counts against their iCloud quota, never ours, and Apple
/// can't hand it to us either. References are CKRecord names.
struct ICloudStore: ClipStore {
    private var database: CKDatabase { CKContainer.default().privateCloudDatabase }

    func save(_ video: URL, clip: UUID, track: Track, day: Day, capturedAt: Date) async throws -> String {
        try await checkAccount()

        // Named after the clip ID, so a retried save overwrites itself instead of duplicating...
        let recordID = CKRecord.ID(recordName: clip.uuidString)
        let record = (try? await database.record(for: recordID)) ?? CKRecord(recordType: "Clip", recordID: recordID)
        record["trackID"] = track.id.uuidString as CKRecordValue
        record["day"] = day.description as CKRecordValue
        record["capturedAt"] = capturedAt as CKRecordValue
        record["video"] = CKAsset(fileURL: video)

        let saved = try await database.save(record)
        return saved.recordID.recordName
    }

    private func checkAccount() async throws {
        guard try await CKContainer.default().accountStatus() == .available else {
            throw ClipStoreError.notAuthorized("iCloud (sign in under Settings)")
        }
    }

    func load(_ reference: String) async throws -> Data {
        let record: CKRecord
        do {
            record = try await database.record(for: CKRecord.ID(recordName: reference))
        } catch let error as CKError where error.code == .unknownItem {
            throw ClipStoreError.notFound
        }
        guard let asset = record["video"] as? CKAsset, let url = asset.fileURL else { throw ClipStoreError.notFound }
        return try Data(contentsOf: url)
    }

    func delete(_ reference: String) async throws {
        do {
            _ = try await database.deleteRecord(withID: CKRecord.ID(recordName: reference))
        } catch let error as CKError where error.code == .unknownItem {}
    }
}
