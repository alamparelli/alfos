import Foundation

/// Safe, parser-free merge of the Alfos MCP server entry into an MCP client's
/// config file. Pure file logic, no UI, no Process, so it is unit-tested in
/// AlfosCore and shared by the cockpit's one-click "Connect". Every mutation backs
/// the original up to `<file>.alfos-backup` first and preserves everything else in
/// the file (other servers in JSON, other tables in TOML).
public enum MCPConfigWriter {
    public static let defaultServerName = "alfos"

    public enum Result: Equatable { case added, updated }

    // MARK: JSON, `mcpServers.<name> = { "command": … }`
    // Claude Desktop, Gemini CLI, Cursor, Claude Code (~/.claude.json).

    public static func jsonHasServer(at url: URL, name: String = defaultServerName) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = obj["mcpServers"] as? [String: Any] else { return false }
        return servers[name] != nil
    }

    /// Merge `mcpServers.<name>.command` into the JSON at `url`, keeping every other
    /// key. Creates the file/parents if absent. Returns whether the entry already existed.
    @discardableResult
    public static func mergeJSON(at url: URL, command: String,
                                 name: String = defaultServerName) throws -> Result {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: url),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = obj
            try? data.write(to: url.appendingPathExtension("alfos-backup"))   // backup before edit
        }
        var servers = (root["mcpServers"] as? [String: Any]) ?? [:]
        let existed = servers[name] != nil
        servers[name] = ["command": command]
        root["mcpServers"] = servers
        let out = try JSONSerialization.data(withJSONObject: root,
                                             options: [.prettyPrinted, .sortedKeys])
        try out.write(to: url)
        return existed ? .updated : .added
    }

    // MARK: TOML, `[mcp_servers.<name>]` with a `command` line. Codex.

    public static func tomlHasServer(at url: URL, name: String = defaultServerName) -> Bool {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        let header = "[mcp_servers.\(name)]"
        return text.components(separatedBy: "\n")
            .contains { $0.trimmingCharacters(in: .whitespaces) == header }
    }

    /// Surgical TOML edit (no parser, no dependency): if `[mcp_servers.<name>]`
    /// exists, replace its `command` line (insert one if missing) and leave every
    /// other line, including user subtables like per-tool approval overrides (left untouched);
    /// otherwise append a fresh block. Returns whether the block existed.
    @discardableResult
    public static func mergeTOML(at url: URL, command: String,
                                 name: String = defaultServerName) throws -> Result {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let header = "[mcp_servers.\(name)]"
        let commandLine = "command = \"\(command)\""

        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            try "\(header)\n\(commandLine)\nargs = []\n"
                .write(to: url, atomically: true, encoding: .utf8)
            return .added
        }
        try? Data(text.utf8).write(to: url.appendingPathExtension("alfos-backup"))   // backup before edit

        var lines = text.components(separatedBy: "\n")
        guard let h = lines.firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces) == header
        }) else {
            let sep = (text.isEmpty || text.hasSuffix("\n")) ? "" : "\n"
            try (text + "\(sep)\n\(header)\n\(commandLine)\nargs = []\n")
                .write(to: url, atomically: true, encoding: .utf8)
            return .added
        }
        // The block runs until the next table header (line starting with '[') or EOF.
        var end = lines.count
        if h + 1 < lines.count {
            for i in (h + 1)..<lines.count
            where lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("[") {
                end = i; break
            }
        }
        if let cmd = (h + 1..<end).first(where: {
            lines[$0].trimmingCharacters(in: .whitespaces).hasPrefix("command")
        }) {
            lines[cmd] = commandLine
        } else {
            lines.insert(commandLine, at: h + 1)
        }
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return .updated
    }

    // MARK: Removal (uninstall)

    public enum Format { case json, toml }

    /// The MCP client config files Alfos knows how to wire, relative to `home`.
    /// Mirrors the catalog in `MCPClients.swift` (AlfosApp), which should consume
    /// this list instead of keeping its own copy.
    public static func knownClientConfigs(home: URL) -> [(url: URL, format: Format)] {
        [
            (home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json"), .json),
            (home.appendingPathComponent(".claude.json"), .json),
            (home.appendingPathComponent(".codex/config.toml"), .toml),
            (home.appendingPathComponent(".gemini/settings.json"), .json),
        ]
    }

    private static func backupURL(_ url: URL) -> URL { url.appendingPathExtension("alfos-backup") }

    /// Put `<file>.alfos-backup` back over the file and delete the backup.
    /// Returns false when there is no backup.
    private static func restoreBackup(for url: URL) throws -> Bool {
        let fm = FileManager.default
        let backup = backupURL(url)
        guard fm.fileExists(atPath: backup.path) else { return false }
        let data = try Data(contentsOf: backup)
        try data.write(to: url)
        try fm.removeItem(at: backup)
        return true
    }

    /// Undo `mergeJSON`: restore the backup if there is one, otherwise delete only
    /// the `mcpServers.<name>` entry. If the restored file still carries the entry
    /// (a backup taken by a later merge), that entry is removed too. Returns true
    /// when the file was restored or an entry was removed.
    @discardableResult
    public static func removeJSONServer(at url: URL, name: String = defaultServerName) throws -> Bool {
        let restored = try restoreBackup(for: url)
        guard let data = try? Data(contentsOf: url),
              var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var servers = root["mcpServers"] as? [String: Any],
              servers[name] != nil else { return restored }
        servers[name] = nil
        root["mcpServers"] = servers
        let out = try JSONSerialization.data(withJSONObject: root,
                                             options: [.prettyPrinted, .sortedKeys])
        try out.write(to: url)
        return true
    }

    /// Undo `mergeTOML`: restore the backup if there is one, otherwise delete only
    /// the `[mcp_servers.<name>]` table (and its subtables). Same residual-entry
    /// rule as `removeJSONServer`.
    @discardableResult
    public static func removeTOMLServer(at url: URL, name: String = defaultServerName) throws -> Bool {
        let restored = try restoreBackup(for: url)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return restored }
        let header = "[mcp_servers.\(name)]"
        let subPrefix = "[mcp_servers.\(name)."
        var lines = text.components(separatedBy: "\n")
        guard let h = lines.firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces) == header
        }) else { return restored }
        // The table runs until the next header that is not one of its own subtables.
        var end = lines.count
        if h + 1 < lines.count {
            for i in (h + 1)..<lines.count {
                let t = lines[i].trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("["), !t.hasPrefix(subPrefix) { end = i; break }
            }
        }
        var start = h
        if start > 0, lines[start - 1].trimmingCharacters(in: .whitespaces).isEmpty { start -= 1 }
        lines.removeSubrange(start..<end)
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return true
    }
}
