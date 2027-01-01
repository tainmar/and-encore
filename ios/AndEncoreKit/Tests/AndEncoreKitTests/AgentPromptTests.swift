import Foundation
import Testing
@testable import AndEncoreKit

struct AgentPromptTests {
    @Test func theWebsiteShowsTheSamePrompt() throws {
        let repository = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardized
        let page = try String(contentsOf: repository.appending(path: "backend/docs/home.html"), encoding: .utf8)
        let shown = try #require(page.firstMatch(of: /<p id="prompt">([^<]*)<\/p>/)).1
            .replacing("{{host}}", with: "https://example.com")
            .replacing("&amp;", with: "&")

        #expect(AgentPrompt.text(server: URL(string: "https://example.com")!) == shown)
        #expect(AgentPrompt.text(server: URL(string: "https://example.com/")!) == shown)
    }

    @Test(arguments: ["https://example.com", "https://example.com/"])
    func theAddressAloneIsTheOneInThePrompt(host: String) throws {
        let server = try #require(URL(string: host))
        let address = AgentPrompt.mcpURL(server: server)

        #expect(address == "https://example.com/api/mcp")
        #expect(AgentPrompt.text(server: server).contains("MCP server: \(address)\n"))
    }
}
