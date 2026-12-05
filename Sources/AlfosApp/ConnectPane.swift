import SwiftUI
import AppKit
import AlfosCore

struct ConnectPane: View {
    @StateObject private var model = MCPConnectModel()

    var body: some View {
        Form {
            Section {
                ForEach(MCPClients.all) { MCPClientRow(client: $0, model: model) }
                if let status = model.status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Connect a client")
            } footer: {
                Text("One click writes the alfos MCP server into the client's own config (a .alfos-backup copy is kept first). Quit and reopen desktop apps; CLIs pick it up on the next run. Add the one(s) you actually use - the first calendar/mail call asks for permission.")
            }

            Section {
                LabeledContent("MCP server") {
                    if let path = model.shimPath {
                        Text(path).font(.caption.monospaced()).textSelection(.enabled)
                            .lineLimit(1).truncationMode(.middle)
                    } else {
                        Text("not found - reinstall Alfos or choose the binary")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button("Choose alfos-mcp...", action: chooseBinary)
                Button("Copy config snippet") {
                    guard let path = model.shimPath else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(MCPSetup.snippet(path: path), forType: .string)
                    model.status = "Snippet copied - paste into any other stdio MCP client (e.g. Cursor)."
                }
                .disabled(model.shimPath == nil)
            } header: {
                Text("Manual / other clients")
            } footer: {
                Text("Any other client that runs a local (stdio) MCP server. The ChatGPT and Gemini desktop apps only take remote HTTP connectors, so they can't run alfos-mcp - use their CLI above.")
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refresh() }
    }

    private func chooseBinary() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: model.shimPath ?? MCPSetup.bundledShimPath)
            .deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url {
            UserDefaults.standard.set(url.path, forKey: "mcpShimPath")
            model.shimPath = url.path
        }
    }
}

/// Resolving the embedded `alfos-mcp` shim binary + the generic config snippet.
/// Per-client one-click registration lives in `MCPClients` / `MCPRegistrar`.
enum MCPSetup {
    /// The `alfos-mcp` stdio shim shipped inside the app bundle. release.sh /
    /// install-local.sh embed + sign it here (mirroring the `alfos` CLI helper);
    /// this is the path an end-user machine actually has. It is self-contained:
    /// it links AlfosCore and routes through the same HarnessRunner as the CLI,
    /// so it needs no running app and no socket.
    static var bundledShimPath: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/alfos-mcp").path
    }

    /// Resolve a *real* shim binary: user override, then the bundled shim, then
    /// (DEBUG only) a local dev build. Returns nil when nothing resolves, callers
    /// must refuse to write a config rather than bake a phantom path. No absolute
    /// dev path ever survives into a shipped (release) binary.
    static func resolvedShimPath() -> String? {
        let fm = FileManager.default
        if let override = UserDefaults.standard.string(forKey: "mcpShimPath"),
           !override.isEmpty, fm.isExecutableFile(atPath: override) { return override }
        if fm.isExecutableFile(atPath: bundledShimPath) { return bundledShimPath }
        #if DEBUG
        for candidate in [
            "\(NSHomeDirectory())/Dev/Projects/alfos/.build/release/alfos-mcp",
            "\(NSHomeDirectory())/Dev/Projects/alfos/.build/debug/alfos-mcp",
        ] where fm.isExecutableFile(atPath: candidate) { return candidate }
        #endif
        return nil
    }

    static func snippet(path: String) -> String {
        """
        {
          "mcpServers": {
            "\(MCPClients.serverName)": { "command": "\(path)" }
          }
        }
        """
    }
}
