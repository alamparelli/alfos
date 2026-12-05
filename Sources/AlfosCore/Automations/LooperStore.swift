import Foundation

/// The looper automations engine, ported fully into Alfos (no external bash CLI).
/// Stateless namespace: reads re-read the store every call (files are tiny;
/// callers guard with equality compares). Mutations live in `LooperEngine.swift`
/// (plist/launchd in `LooperPlist`/`LooperLaunchd`), execution in `LooperRunner`.
public enum LooperEngine {

    // MARK: Paths, 0.3.4 "an automation is a folder" layout

    /// Engine root = the product home (`~/alfos`, via `ConfigDir`). One folder per
    /// automation under `home/automations/<name>/` (`loop.json` + `AGENT.md` +
    /// `JOURNAL.md`); per-machine runtime (state/logs/run) under `home/.runtime/`.
    public static var home: URL { ConfigDir.url }

    public static var automationsDir: URL { home.appendingPathComponent("automations", isDirectory: true) }
    static var runtimeDir: URL     { home.appendingPathComponent(".runtime", isDirectory: true) }

    static func loopDir(_ name: String) -> URL    { automationsDir.appendingPathComponent(name, isDirectory: true) }
    static func defURL(_ name: String) -> URL     { loopDir(name).appendingPathComponent("loop.json") }
    static func agentURL(_ name: String) -> URL   { loopDir(name).appendingPathComponent("AGENT.md") }
    static func journalURL(_ name: String) -> URL { loopDir(name).appendingPathComponent("JOURNAL.md") }

    static var logsDir: URL  { runtimeDir.appendingPathComponent("logs", isDirectory: true) }
    static var runDir: URL   { runtimeDir.appendingPathComponent("run", isDirectory: true) }
    static var stateDir: URL { runtimeDir.appendingPathComponent("state", isDirectory: true) }

    public static func logURL(_ name: String) -> URL { logsDir.appendingPathComponent("\(name).log") }
    static var tmuxSocket: URL { runDir.appendingPathComponent("looper.sock") }

    static let launchdLabelPrefix = "be.obsidian-it.alf.looper"
    /// Label prefix used before 0.4.0; migrated at app launch (see LooperMigration).
    static let legacyLaunchdLabelPrefix = "eu.lamparelli.looper"
    static func launchdLabel(_ name: String) -> String { "\(launchdLabelPrefix).\(name)" }
    /// LaunchAgents directory; `ALFOS_LAUNCH_AGENTS_DIR` overrides it (test seam).
    static var launchAgentsDir: URL {
        if let override = ProcessInfo.processInfo.environment["ALFOS_LAUNCH_AGENTS_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
    }
    static func plistURL(_ name: String) -> URL {
        launchAgentsDir.appendingPathComponent("\(launchdLabel(name)).plist")
    }

    /// Absolute path to the `alfos` binary that launchd must exec (`auto-run`) and
    /// that `tool` automations call (`alfos run <tool>`). launchd runs see a bare
    /// PATH, so it must be absolute. Resolution order:
    ///   1. We ARE the CLI (launchd / `alfos run` context) → our own executable.
    ///   2. We're the cockpit app → the embedded helper at Contents/Helpers/alfos
    ///      (release.sh / install-local.sh inject + sign it, alongside alfos-mcp).
    ///   3. Dev fallback (DEBUG only) → the SPM debug build on this machine.
    /// Because (2) bakes the install location into the plist, the app re-syncs all
    /// agents at launch when it has moved (`LooperEngine.resyncIfRelocated`).
    public static var alfosBinaryForLaunchd: String {
        let fm = FileManager.default
        if let exe = Bundle.main.executablePath,
           (exe as NSString).lastPathComponent == "alfos",
           fm.isExecutableFile(atPath: exe) {
            return exe
        }
        let helper = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/alfos").path
        if fm.isExecutableFile(atPath: helper) { return helper }
        #if DEBUG
        // Dev only, never bake an absolute dev path into a shipped (release) binary.
        let devBuild = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Dev/Projects/alfos/.build/debug/alfos").path
        if fm.isExecutableFile(atPath: devBuild) { return devBuild }
        #endif
        // Release with no resolvable helper: return the (missing) bundled path so a
        // broken install fails loudly instead of pointing launchd at a phantom path.
        return helper
    }

    /// Ensure the store layout exists (idempotent), home dir and `.gitignore` first.
    static func ensureLayout() {
        ConfigDir.ensureHome()
        let fm = FileManager.default
        for d in [automationsDir, logsDir, runDir, stateDir] {
            try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        try? fm.createDirectory(at: launchAgentsDir, withIntermediateDirectories: true)
    }

    // MARK: Read (direct file access, no process)

    /// An automation = a subfolder of `automations/` that holds a `loop.json`.
    public static func list() -> [Automation] {
        ensureLayout()
        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: automationsDir, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        return dirs
            .map { $0.lastPathComponent }
            .filter { FileManager.default.fileExists(atPath: defURL($0).path) }
            .compactMap { read(defURL($0)) }
            .sorted { $0.name < $1.name }
    }

    /// Raw loop object on disk (for an `edit` overlay). nil = missing/unreadable.
    static func rawObject(_ name: String) -> [String: Any]? {
        guard let data = try? Data(contentsOf: defURL(name)),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        return obj
    }

    static func read(_ url: URL) -> Automation? {
        guard let data = try? Data(contentsOf: url),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let name = obj["name"] as? String else { return nil }

        let command = obj["command"] as? String
        let storedKind = obj["kind"] as? String ?? "agent"
        let kind: Automation.Kind
        if storedKind == "script" {
            kind = (command?.contains(" run ") == true && command?.contains("alfos") == true) ? .tool : .script
        } else {
            kind = .agent
        }

        let schedule: Automation.Schedule
        let s = obj["schedule"] as? [String: Any] ?? [:]
        switch s["type"] as? String {
        case "calendar":
            schedule = .calendar(hour: s["hour"] as? Int ?? 9, minute: s["minute"] as? Int ?? 0)
        case "hours":
            schedule = .hours(s["hours"] as? [Int] ?? [], minute: s["minute"] as? Int ?? 0)
        case "weekly":
            // MUST be explicit: this switch falls through to .interval on `default`,
            // so a weekly config would silently misdecode as an interval (auto.add had no weekly cadence).
            schedule = .weekly(weekday: s["weekday"] as? Int ?? 1,
                               hour: s["hour"] as? Int ?? 9,
                               minute: s["minute"] as? Int ?? 0)
        default:
            schedule = .interval(minutes: s["everyMinutes"] as? Int ?? 360)
        }

        // Engine-observed state: mkdir-lock with live PID = running; the
        // state file records the last completed run.
        let lock = runDir.appendingPathComponent("\(name).lock.d")
        var running = false
        if FileManager.default.fileExists(atPath: lock.path),
           let pidStr = try? String(contentsOf: lock.appendingPathComponent("pid"), encoding: .utf8),
           let pid = Int32(pidStr.trimmingCharacters(in: .whitespacesAndNewlines)) {
            running = kill(pid, 0) == 0
        }
        // The prompt now lives in AGENT.md (single source of truth, kills the old
        // "loop.json prompt silently overrides the cwd CLAUDE.md" footgun). A legacy
        // inline prompt still reads as a fallback.
        let prompt = (try? String(contentsOf: agentURL(name), encoding: .utf8))
            ?? (obj["prompt"] as? String)

        // Runtime state (per-machine): last run + the `enabled` flag, moved out of
        // loop.json so the versioned config stays portable across machines.
        var lastRun: Date?
        var lastExit: Int?
        var enabled = obj["enabled"] as? Bool ?? true
        let stateURL = stateDir.appendingPathComponent("\(name).json")
        if let sd = try? Data(contentsOf: stateURL),
           let st = (try? JSONSerialization.jsonObject(with: sd)) as? [String: Any] {
            lastExit = st["lastExit"] as? Int
            if let en = st["enabled"] as? Bool { enabled = en }
            if let iso = st["lastRun"] as? String {
                lastRun = ISO8601DateFormatter().date(from: iso)
            }
        }

        return Automation(
            name: name,
            kind: kind,
            prompt: prompt,
            command: command,
            model: obj["model"] as? String,
            client: obj["client"] as? String ?? "claude",
            effort: obj["effort"] as? String,
            cwd: obj["cwd"] as? String,
            addDirs: obj["addDirs"] as? [String] ?? [],
            unattendedBypass: obj["dangerous"] as? Bool ?? false,
            schedule: schedule,
            visible: obj["visible"] as? Bool ?? true,
            screen: obj["screen"] as? Int,
            notifyOnFail: obj["notifyOnFail"] as? Bool ?? false,
            enabled: enabled,
            isSystem: obj["system"] as? Bool ?? false,
            running: running,
            lastRun: lastRun,
            lastExit: lastExit)
    }

    // MARK: Shared helpers

    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Read-modify-write the per-machine runtime state JSON, preserving keys the
    /// caller doesn't touch (writing lastRun never clobbers `enabled`, and vice
    /// versa). THE single writer for `.runtime/state/<name>.json`, the run
    /// supervisor, the pause toggle, and orphan reconciliation all go through here.
    static func mergeState(_ name: String, _ mutate: (inout [String: Any]) -> Void) {
        try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        let url = stateDir.appendingPathComponent("\(name).json")
        var st = (try? Data(contentsOf: url))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        mutate(&st)
        if let data = try? JSONSerialization.data(withJSONObject: st, options: [.sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// UTC ISO-8601 timestamp, the exact shape `read()` parses back for `lastRun`.
    static func isoUTC(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: date)
    }

    public enum EngineError: Error, CustomStringConvertible {
        case noSuchLoop(String)
        case alreadyExists(String)
        case notRunning(String)
        public var description: String {
            switch self {
            case .noSuchLoop(let n):    return "no such automation: \(n)"
            case .alreadyExists(let n): return "automation '\(n)' already exists (use edit)"
            case .notRunning(let n):    return "'\(n)' is not running"
            }
        }
    }
}
