import SwiftUI
import AppKit
import AlfosCore

// One-click "connect" for every MCP client Alfos knows how to register itself into.
//
// `MCPClients.all` is the SINGLE source of truth: add a row to support a new client
// and the Connect pane + onboarding rebuild themselves off it (mirrors the
// `AgentClients` looper catalog). Each target knows where its config lives and how
// to merge the `alfos` server entry, always backing up first, never clobbering the
// rest of the file. The actual server is the embedded `alfos-mcp` stdio shim
// (`MCPSetup.resolvedShimPath`); every client routes through the same HarnessRunner
// (autonomy gate + approval queue + audit).

// MARK: - Catalog

struct MCPClientTarget: Identifiable {
    enum Kind { case desktopApp, cli }

    /// How the `alfos` entry is written into this client's config.
    enum Strategy {
        /// JSON config with a top-level `mcpServers` object, Claude Desktop,
        /// Gemini CLI, Cursor. Merge-in, siblings preserved.
        case jsonMcpServers(URL)
        /// TOML config with `[mcp_servers.<name>]` tables, Codex. Surgical: fix the
        /// `command` line in an existing block, else append one; user subtables kept.
        case tomlMcpServers(URL)
        /// Mutate via the client's own CLI, Claude Code (`claude mcp add -s user`).
        /// `binaries` are searched in common install dirs; if none resolves the row
        /// hands back a copyable command. `verifyURL` is read to detect prior registration.
        case cliCommand(binaries: [String], args: (_ shim: String) -> [String],
                        copyable: (_ shim: String) -> String, verifyURL: URL)
    }

    let id: String          // unique catalog id
    let visualID: String    // AgentClientVisuals key (claude / codex / gemini)
    let name: String
    let kind: Kind
    let strategy: Strategy
    let detect: () -> Bool  // is the client present on this machine?

    var isInstalled: Bool { detect() }
    var kindLabel: String { kind == .desktopApp ? "Desktop app" : "CLI" }
}

private func mcpHome(_ rel: String) -> URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(rel)
}
private func mcpExists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

enum MCPClients {
    static let serverName = "alfos"

    /// Display order: the GUI everyone can one-click, then the CLIs the
    /// onboarding lists. Gemini CLI was dropped as obsolete; `alfos uninstall`
    /// still unwires an existing `.gemini/settings.json` entry. Desktop
    /// ChatGPT/Gemini are intentionally absent, they take only remote HTTP
    /// connectors, so they can't run a local stdio server.
    static let all: [MCPClientTarget] = [
        MCPClientTarget(
            id: "claude-desktop", visualID: "claude", name: "Claude Desktop", kind: .desktopApp,
            strategy: .jsonMcpServers(mcpHome("Library/Application Support/Claude/claude_desktop_config.json")),
            detect: { mcpExists("/Applications/Claude.app") }),
        MCPClientTarget(
            id: "claude-code", visualID: "claude", name: "Claude Code", kind: .cli,
            strategy: .cliCommand(
                binaries: ["claude"],
                args: { ["mcp", "add", "-s", "user", serverName, $0] },
                copyable: { "claude mcp add -s user \(serverName) \"\($0)\"" },
                verifyURL: mcpHome(".claude.json")),
            detect: { MCPRegistrar.resolveBinary("claude") != nil || mcpExists(mcpHome(".claude.json").path) }),
        MCPClientTarget(
            id: "codex", visualID: "codex", name: "Codex CLI", kind: .cli,
            strategy: .tomlMcpServers(mcpHome(".codex/config.toml")),
            detect: { mcpExists(mcpHome(".codex").path) || MCPRegistrar.resolveBinary("codex") != nil }),
    ]
}

// MARK: - Registrar (the factory write side)

enum MCPRegistrar {
    enum Outcome: Equatable {
        case added                 // entry created
        case updated               // entry existed, refreshed
        case ranCommand            // wrote via the client's own CLI
        case needsManual(String)   // CLI absent, caller should surface this command
    }

    static func isRegistered(_ t: MCPClientTarget) -> Bool {
        let name = MCPClients.serverName
        switch t.strategy {
        case .jsonMcpServers(let url):            return MCPConfigWriter.jsonHasServer(at: url, name: name)
        case .cliCommand(_, _, _, let verifyURL): return MCPConfigWriter.jsonHasServer(at: verifyURL, name: name)
        case .tomlMcpServers(let url):            return MCPConfigWriter.tomlHasServer(at: url, name: name)
        }
    }

    @discardableResult
    static func register(_ t: MCPClientTarget, shimPath: String) throws -> Outcome {
        let name = MCPClients.serverName
        switch t.strategy {
        case .jsonMcpServers(let url):
            return outcome(try MCPConfigWriter.mergeJSON(at: url, command: shimPath, name: name))
        case .tomlMcpServers(let url):
            return outcome(try MCPConfigWriter.mergeTOML(at: url, command: shimPath, name: name))
        case .cliCommand(let bins, let args, let copyable, _):
            guard let bin = bins.lazy.compactMap(resolveBinary).first else {
                return .needsManual(copyable(shimPath))
            }
            try runCommand(bin, args(shimPath))
            return .ranCommand
        }
    }

    // MARK: helpers

    private static func outcome(_ r: MCPConfigWriter.Result) -> Outcome { r == .added ? .added : .updated }

    private static func runCommand(_ bin: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        p.standardOutput = Pipe()
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(domain: "MCPRegistrar", code: Int(p.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: msg.isEmpty ? "command exited \(p.terminationStatus)" : msg])
        }
    }

    /// GUI apps inherit a minimal PATH, so resolve client CLIs from the usual spots.
    static func resolveBinary(_ name: String) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dirs = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
                    "/usr/bin", "\(home)/.bun/bin", "\(home)/.npm-global/bin", "\(home)/.deno/bin"]
        let fm = FileManager.default
        for d in dirs {
            let p = "\(d)/\(name)"
            if fm.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }
}

// MARK: - Shared UI

/// Backing state for the Connect rows, shared by the Settings pane and onboarding
/// so both stay in lockstep with the catalog.
@MainActor final class MCPConnectModel: ObservableObject {
    @Published var shimPath: String? = MCPSetup.resolvedShimPath()
    @Published var registered: Set<String> = []
    @Published var busyID: String?
    @Published var status: String?

    func refresh() {
        shimPath = MCPSetup.resolvedShimPath()
        registered = Set(MCPClients.all.filter { MCPRegistrar.isRegistered($0) }.map(\.id))
    }

    func register(_ client: MCPClientTarget) {
        guard !InstallLocation.refusesWiring else {
            status = InstallLocation.moveFirstMessage
            let alert = NSAlert()
            alert.messageText = InstallLocation.moveFirstMessage
            alert.informativeText = InstallLocation.moveFirstExplanation
            alert.alertStyle = .warning
            alert.runModal()
            return
        }
        guard let shim = shimPath else {
            status = "No alfos-mcp server in the app bundle. Reinstall Alfos."
            return
        }
        busyID = client.id
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try MCPRegistrar.register(client, shimPath: shim) }
            DispatchQueue.main.async {
                self.busyID = nil
                switch result {
                case .success(let outcome): self.apply(outcome, client)
                case .failure(let error):   self.status = "\(client.name): failed - \(error.localizedDescription)"
                }
                self.refresh()
            }
        }
    }

    private func apply(_ outcome: MCPRegistrar.Outcome, _ client: MCPClientTarget) {
        switch outcome {
        case .added, .updated:
            let verb = outcome == .added ? "added" : "updated"
            let load = client.kind == .desktopApp ? "Quit and reopen it to load." : "It loads on the next run."
            status = "\(client.name): \(verb). \(load)"
        case .ranCommand:
            status = "\(client.name): registered via its CLI. It loads on the next run."
        case .needsManual(let command):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            status = "\(client.name): CLI not found on PATH - command copied, run it in your terminal."
        }
    }
}

/// One catalog row: icon + name + state + Add/Update.
struct MCPClientRow: View {
    let client: MCPClientTarget
    @ObservedObject var model: MCPConnectModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: AgentClientVisuals.icon(client.visualID))
                .foregroundStyle(AgentClientVisuals.color(client.visualID))
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(client.name)
                Text(client.kindLabel).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            if model.registered.contains(client.id) {
                Label("Connected", systemImage: "checkmark.circle.fill")
                    .labelStyle(.titleAndIcon).foregroundStyle(.green).font(.caption)
            } else if !client.isInstalled {
                Text("not detected").font(.caption).foregroundStyle(.secondary)
            }
            Button(model.registered.contains(client.id) ? "Update" : "Add") {
                model.register(client)
            }
            .disabled(model.shimPath == nil || model.busyID != nil)
            .help(InstallLocation.refusesWiring ? InstallLocation.moveFirstMessage : "")
        }
    }
}
