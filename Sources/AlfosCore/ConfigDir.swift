import Foundation

/// Canonical on-disk location for Alfos data, the unified DB (`alfos.sqlite`),
/// the pending-approval queue, `config.json`, AND the automations folder
/// (`automations/`) + engine runtime (`.runtime/`).
///
/// As of 0.3.4 this is **`~/alfos/`**, the single visible "home of the product"
/// (mental model: *an automation is a folder in `~/alfos/automations`*). It used
/// to be `~/Library/Application Support/alfos/`; that layout is no longer migrated.
///
/// All three Alfos processes (cockpit `Alfos.app`, the `alfos` launchd helper,
/// the MCP bridge) are non-sandboxed Developer ID and link this same `AlfosCore`,
/// so they all resolve to the identical real path and share the store.
public enum ConfigDir {
    public static var url: URL {
        // `ALFOS_HOME` redirects the whole home (tests, isolated dry-runs, multiple
        // profiles). Unset in normal use → `~/alfos`.
        if let override = ProcessInfo.processInfo.environment["ALFOS_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("alfos", isDirectory: true)
    }

    /// The unified SQLite file. UI "show storage location" links resolve here.
    public static var databaseFile: URL {
        url.appendingPathComponent("alfos.sqlite")
    }

    /// Create the data directory with owner-only POSIX perms + the
    /// data-at-rest hardening. Idempotent; safe to call on every DB open.
    public static func ensure() throws {
        ensureHome()
        DataProtection.harden(directory: url)
    }

    /// Create the home (mode 0700) and its `.gitignore` if missing. Never overwrites.
    static func ensureHome() {
        let fm = FileManager.default
        try? fm.createDirectory(at: url, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        let gi = url.appendingPathComponent(".gitignore")
        guard !fm.fileExists(atPath: gi.path) else { return }
        try? gitignoreBody.write(to: gi, atomically: true, encoding: .utf8)
    }

    /// `git init ~/alfos` should version ONLY your automations/. Everything else
    /// (DB, runtime, pending, config) is per-machine or secret.
    private static let gitignoreBody = """
    # Alfos home. Version only your automations/ - everything else is
    # per-machine runtime, databases, the pending queue, or secrets.
    /*
    !/automations/
    !/.gitignore
    """
}
