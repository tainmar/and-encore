import AndEncoreKit
import CloudKit
import Foundation

/// The user's private CloudKit database: counts against their iCloud quota, never ours, and Apple
/// can't hand it to us either. References are CKRecord names.
struct ICloudStore: ClipStore {
    private var database: CKDatabase { CKContainer.default().privateCloudDatabase }

    func save(_ jpeg: Data, clip: UUID, track: Track, day: Day, capturedAt: Date) async throws -> String {
        try await checkAccount()

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jpg")
        try jpeg.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        // Named after the clip ID, so a retried save overwrites itself instead of duplicating...
        let recordID = CKRecord.ID(recordName: clip.uuidString)
        let record = (try? await database.record(for: recordID)) ?? CKRecord(recordType: "DailyClip", recordID: recordID)
        record["trackID"] = track.id.uuidString as CKRecordValue
        record["day"] = day.description as CKRecordValue
        record["capturedAt"] = capturedAt as CKRecordValue
        record["image"] = CKAsset(fileURL: file)

        let saved = try await database.save(record)
        return saved.recordID.recordName
    }

    /// Where the clips are that a stopped move already copied, without downloading them.
    func places(of clips: [UUID]) async throws -> [UUID: String] {
        try await checkAccount()
        var places: [UUID: String] = [:]
        // CloudKit answers for 400 records at most...
        for start in stride(from: 0, to: clips.count, by: 200) {
            let batch = clips[start..<min(start + 200, clips.count)]
            let names = batch.map { CKRecord.ID(recordName: $0.uuidString) }
            for (id, result) in try await database.records(for: names, desiredKeys: []) {
                if case .success = result, let clip = UUID(uuidString: id.recordName) { places[clip] = id.recordName }
            }
        }
        return places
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
        guard let asset = record["image"] as? CKAsset, let url = asset.fileURL else { throw ClipStoreError.notFound }
        return try Data(contentsOf: url)
    }

    func delete(_ reference: String) async throws {
        do {
            _ = try await database.deleteRecord(withID: CKRecord.ID(recordName: reference))
        } catch let error as CKError where error.code == .unknownItem {}
    }
}
