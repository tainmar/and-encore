import Foundation

/// What people paste into their AI assistant, whichever one it is. The website shows the same words
/// (`backend/docs/home.html`), and a test compares them. Menus change, so where to click in each
/// product is in the guide on the server, not here.
public enum AgentPrompt {
    public static func text(server: URL) -> String {
        let host = trimmed(server)
        return """
        Connect to & encore, the app where I take a clip a day, and help me with my clips.

        It has a remote MCP server: \(mcpURL(server: server))
        I sign in with Apple in my browser (OAuth). There is no key or password to give you.

        1. If you can add an MCP server yourself, add this one under the name and-encore, and open the sign-in page for me.
        2. If you can't, guide me one step at a time: where in your settings do I add a custom MCP server or connector, and what do I enter? The steps for several assistants are at \(host)/api/agents.md. Tell me if I need a computer or a new chat for it. If you or my plan can't connect to it, say so.
        3. Once connected, list my tracks and ask me what I'd like: look at some clips, make a video, or add old ones.
        """
    }

    /// For assistants whose settings only ask for the server's address.
    public static func mcpURL(server: URL) -> String { "\(trimmed(server))/api/mcp" }

    private static func trimmed(_ server: URL) -> String {
        server.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}
