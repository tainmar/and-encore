import Foundation
import Testing

/// App Store Connect takes the upload, then refuses the build by email when an App Intent's text names Apple or
/// one of its products (ITMS-90626, "cannot contain 'iphone'"). Apple publishes no list: these are the words
/// developers have seen refused, plus iPad. Any text in a file that can declare intents or controls counts.
struct AppIntentWordsTests {
    static let refused = ["apple", "siri", "iphone", "ipad", "mac"]

    @Test func noIntentTextHoldsAWordAppleRefuses() throws {
        let files = try Self.files()
        let declaring = try files.filter { $0.pathExtension == "swift" }
            .map { (name: $0.lastPathComponent, code: try String(contentsOf: $0, encoding: .utf8)) }
            .filter { $0.code.contains(/import (AppIntents|WidgetKit)/) }
        #expect(declaring.contains { $0.name == "FilmClipIntent.swift" })

        for (name, code) in declaring {
            for text in Self.texts(in: code) {
                let words = Self.refused.filter(text.lowercased().contains)
                #expect(words.isEmpty, "\(name): \(text)")
            }
        }
    }

    /// Apple checks translations too. There are none yet, so nothing here reads them.
    @Test func thereAreNoTranslationsToCheck() throws {
        let translations = try Self.files().filter { ["strings", "stringsdict", "xcstrings"].contains($0.pathExtension) }
        #expect(translations.isEmpty, "Check the App Intent texts in these for the refused words as well")
    }

    @Test func findsTextOnOneLineAndOnSeveral() {
        let code = #"""
            /// "iPhone" in a comment is fine.
            let title = "On \"iPhone\""
            let description = """
                For your Mac
                """
            """#
        #expect(Self.texts(in: code).map { text in Self.refused.filter(text.lowercased().contains) } == [["iphone"], ["mac"]])
    }

    private static func files() throws -> [URL] {
        let ios = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../..").standardized
        let all = try #require(FileManager.default.enumerator(at: ios, includingPropertiesForKeys: nil, options: .skipsHiddenFiles))
        // build/ is where xcodebuild puts archives and results.
        return all.compactMap { $0 as? URL }.filter { !$0.path.hasPrefix(ios.appending(path: "build/").path) }
    }

    private static func texts(in code: String) -> [String] {
        code.split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
            .matches(of: /"""[\s\S]*?"""|"(?:\\.|[^"\\\n])*"/)
            .map { String($0.0) }
    }
}
