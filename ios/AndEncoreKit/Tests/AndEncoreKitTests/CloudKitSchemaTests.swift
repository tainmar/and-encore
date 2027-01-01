import Foundation
import Testing

/// TestFlight and App Store builds can't add a field to iCloud: saving one that isn't in the schema fails
/// for everyone. So everything ICloudStore writes must be in cloudkit-schema.ckdb.
struct CloudKitSchemaTests {
    @Test func theSchemaDeclaresEverythingTheAppSavesToICloud() throws {
        let ios = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../..").standardized
        let store = try String(contentsOf: ios.appending(path: "AndEncore/Stores/ICloudStore.swift"), encoding: .utf8)
        let schema = try String(contentsOf: ios.appending(path: "cloudkit-schema.ckdb"), encoding: .utf8)

        let types = Set(store.matches(of: /recordType: "(\w+)"/).map { String($0.1) })
        #expect(types == ["DailyClip"])
        #expect(schema.contains("RECORD TYPE DailyClip ("))

        let saved = Set(store.matches(of: /record\["(\w+)"\] =/).map { String($0.1) })
        let declared = Set(schema.matches(of: /(\w+) +(?:STRING|TIMESTAMP|ASSET),/).map { String($0.1) })
        #expect(!saved.isEmpty)
        #expect(saved.subtracting(declared).isEmpty)
    }
}
