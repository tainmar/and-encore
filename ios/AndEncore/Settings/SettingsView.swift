import AndEncoreKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    /// Nobody finds this in iOS by themselves, and an app can't add it for them.
    private var lockScreenHelp: LocalizedStringKey {
        if #available(iOS 18, *) {
            "Touch and hold your Lock Screen and tap Customize, then Lock Screen. Remove one of the two buttons at the bottom, tap the empty spot and choose & encore. It takes clips without unlocking."
        } else {
            "Touch and hold your Lock Screen and tap Customize, then Lock Screen. Tap the row under the clock and add & encore. It opens the camera once you unlock."
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if let user = model.user {
                    Section("Account") {
                        LabeledContent("Name", value: user.name.isEmpty ? "—" : user.name)
                        if let email = user.email { LabeledContent("Email", value: email) }
                    }
                }
                Section("Camera on the Lock Screen") {
                    Text(lockScreenHelp)
                }
                Section {
                    NavigationLink("Recently deleted") { RecentlyDeletedView() }
                } footer: {
                    Text("Deleted tracks, and clips on & encore Cloud, can be restored for 7 days.")
                }
                Section {
                    NavigationLink("Connect an AI agent") { ConnectionsView() }
                } footer: {
                    Text("It can look at your clips, make a film of them, or cut new ones from your old videos.")
                }
                Section {
                    Button("Sign out") {
                        Task {
                            await model.signOut()
                            dismiss()
                        }
                    }
                    Button("Delete account", role: .destructive) { confirmDelete = true }
                }
            }
            .paperList()
            .navigationTitle("Settings")
            .toolbar { Button("Done") { dismiss() } }
            .confirmationDialog("Delete your account?", isPresented: $confirmDelete) {
                Button("Delete account and server data", role: .destructive) {
                    Task {
                        await model.deleteAccount()
                        dismiss()
                    }
                }
            } message: {
                Text("Removes your tracks and anything stored on & encore's servers. Clips in iCloud, Drive or Apple Photos are not touched.")
            }
        }
    }
}

struct ConnectionsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var connections: [Connection] = []
    @State private var copied: String?

    private let prompt = AgentPrompt.text(server: Config.apiURL)
    private let mcpURL = AgentPrompt.mcpURL(server: Config.apiURL)

    var body: some View {
        List {
            Section {
                CopyButton("Copy the prompt", text: prompt, copied: $copied)
                Text(verbatim: prompt).font(.callout).textSelection(.enabled)
            } header: {
                Text("Paste this into your AI assistant")
            }

            Section {
                CopyButton("Copy the MCP URL", text: mcpURL, copied: $copied)
                Text(verbatim: mcpURL).font(.callout).textSelection(.enabled)
            } header: {
                Text("Or add the MCP server yourself")
            } footer: {
                Text("If it asks how to sign in, choose OAuth. There is no key.\n\nWorks with any assistant that can connect to a remote MCP server. Many only let you add one on their website, on a computer.\n\nIt can look at your clips and add new ones, never delete. Clips that aren't on & encore's servers are sent only after you say yes on this phone.")
            }

            if !connections.isEmpty {
                Section {
                    ForEach(connections) { connection in
                        VStack(alignment: .leading) {
                            Text(connection.name)
                            Text(connection.lastUsedAt.map { "Used \($0.formatted(.relative(presentation: .named)))" } ?? "Never used")
                                .font(.tiny).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets { disconnect(connections[index]) }
                    }
                } header: {
                    Text("Connected")
                } footer: {
                    Text("Swipe left to disconnect one.")
                }
            }
        }
        .paperList()
        .navigationTitle("AI agents")
        // Connecting happens in the browser, so the list may have grown when the person comes back.
        .task(id: scenePhase) { if scenePhase == .active { await load() } }
    }

    private func load() async {
        if let loaded = await model.run({ try await model.api.connections() }) { connections = loaded }
    }

    /// The list is read again either way: an agent that is still connected must not look gone.
    private func disconnect(_ connection: Connection) {
        Task {
            await model.run { try await model.api.disconnect(connection.id) }
            await load()
        }
    }
}

private struct CopyButton: View {
    let title: LocalizedStringKey
    let text: String
    /// Shared by the buttons of a screen: copying one thing replaces the other.
    @Binding var copied: String?

    init(_ title: LocalizedStringKey, text: String, copied: Binding<String?>) {
        self.title = title
        self.text = text
        _copied = copied
    }

    var body: some View {
        Button(copied == text ? "Copied" : title) {
            UIPasteboard.general.string = text
            copied = text
        }
        .buttonStyle(.bordered)
    }
}
