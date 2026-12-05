import Foundation

/// `alfos uninstall`: undoes what the installer and the cockpit wired into the
/// user's account. Never touches TCC grants or Keychain items (those need the
/// owner to act in System Settings / Keychain Access), and never deletes
/// `ConfigDir.url` unless `purge` is set.
public enum Uninstaller {

    public struct Report {
        public var lines: [String] = []
    }

    /// Marker a CLI symlink target must contain for us to consider it ours.
    static let helperMarker = "Alfos.app/Contents/Helpers/alfos"

    static func cliLink(home: URL) -> URL {
        home.appendingPathComponent(".local/bin/alfos")
    }

    static func licenseToken() -> URL {
        ConfigDir.url.appendingPathComponent(".license/token.json")
    }

    /// Destination of `home/.local/bin/alfos` when it is a symlink into the app
    /// bundle helper; nil for anything else (regular file, foreign symlink, absent).
    static func ownedCLILinkDestination(home: URL) -> String? {
        let fm = FileManager.default
        let link = cliLink(home: home)
        guard let attrs = try? fm.attributesOfItem(atPath: link.path),
              attrs[.type] as? FileAttributeType == .typeSymbolicLink,
              let dest = try? fm.destinationOfSymbolicLink(atPath: link.path),
              dest.contains(helperMarker) else { return nil }
        return dest
    }

    private static func fileExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// Human-readable description of what `run` would do, without changing anything.
    public static func plan(home: URL, purge: Bool) -> [String] {
        var lines: [String] = []
        let agents = LooperEngine.launchAgentsDir
        lines.append("Remove Alfos looper LaunchAgents (\(LooperEngine.launchdLabelPrefix).* and \(LooperEngine.legacyLaunchdLabelPrefix).*) from \(agents.path)")
        for client in MCPConfigWriter.knownClientConfigs(home: home) where fileExists(client.url) {
            let has = client.format == .json
                ? MCPConfigWriter.jsonHasServer(at: client.url)
                : MCPConfigWriter.tomlHasServer(at: client.url)
            let backup = fileExists(client.url.appendingPathExtension("alfos-backup"))
            if has || backup {
                lines.append("Unwire the \(MCPConfigWriter.defaultServerName) MCP server in \(client.url.path)" + (backup ? " (restore backup)" : ""))
            }
        }
        if ownedCLILinkDestination(home: home) != nil {
            lines.append("Remove the CLI symlink \(cliLink(home: home).path)")
        }
        if fileExists(licenseToken()) {
            lines.append("Remove leftover licence file \(licenseToken().path)")
        }
        if purge {
            lines.append("Delete the whole data directory \(ConfigDir.url.path) (automations, audit log, database)")
        } else {
            lines.append("Keep your data directory \(ConfigDir.url.path) (use --purge to delete it)")
        }
        lines.append("Not touched: macOS privacy (TCC) grants, Keychain items, /Applications/Alfos.app")
        return lines
    }

    public static func run(home: URL, purge: Bool) -> Report {
        var report = Report()
        let fm = FileManager.default

        let removedAgents = LooperEngine.uninstallLaunchAgents()
        if removedAgents.isEmpty {
            report.lines.append("LaunchAgents: none found")
        } else {
            for name in removedAgents { report.lines.append("LaunchAgent removed: \(name)") }
        }

        for client in MCPConfigWriter.knownClientConfigs(home: home) where fileExists(client.url) {
            let hadBackup = fileExists(client.url.appendingPathExtension("alfos-backup"))
            do {
                let changed = client.format == .json
                    ? try MCPConfigWriter.removeJSONServer(at: client.url)
                    : try MCPConfigWriter.removeTOMLServer(at: client.url)
                if changed {
                    report.lines.append((hadBackup ? "MCP config restored from backup: " : "MCP entry removed: ") + client.url.path)
                } else {
                    report.lines.append("MCP config untouched (no alfos entry): \(client.url.path)")
                }
            } catch {
                report.lines.append("MCP config FAILED: \(client.url.path): \(error.localizedDescription)")
            }
        }

        let link = cliLink(home: home)
        if ownedCLILinkDestination(home: home) != nil {
            do {
                try fm.removeItem(at: link)
                report.lines.append("CLI symlink removed: \(link.path)")
            } catch {
                report.lines.append("CLI symlink FAILED: \(link.path): \(error.localizedDescription)")
            }
        } else if fm.fileExists(atPath: link.path) || (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil {
            report.lines.append("CLI path left alone (not an Alfos app symlink): \(link.path)")
        }

        let token = licenseToken()
        if fileExists(token) {
            do {
                try fm.removeItem(at: token)
                report.lines.append("Licence residue removed: \(token.path)")
            } catch {
                report.lines.append("Licence residue FAILED: \(token.path): \(error.localizedDescription)")
            }
        }

        let data = ConfigDir.url
        if purge {
            if fileExists(data) {
                do {
                    try fm.removeItem(at: data)
                    report.lines.append("Data directory deleted: \(data.path)")
                } catch {
                    report.lines.append("Data directory FAILED: \(data.path): \(error.localizedDescription)")
                }
            } else {
                report.lines.append("Data directory not found: \(data.path)")
            }
        } else {
            report.lines.append("Data directory kept: \(data.path)")
        }

        report.lines.append("Not touched: macOS privacy (TCC) grants (System Settings > Privacy & Security), Keychain items, /Applications/Alfos.app (drag it to the Trash)")
        return report
    }
}
