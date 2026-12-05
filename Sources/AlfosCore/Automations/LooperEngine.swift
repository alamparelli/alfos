import Foundation

// Mutations + live-run control, the native port of the `bin/looper` subcommands.
// Each writes the loop JSON / launchd state directly (no external CLI). The
// observer surfaces (cockpit, `auto.*` tools, MCP) call these unchanged.

extension LooperEngine {

    // MARK: CRUD

    /// Create a new loop. Throws if one already exists (use `edit`). Writes the
    /// loop folder: `loop.json` (config), `AGENT.md` (the prompt, agent loops),
    /// and the per-machine `enabled` flag into runtime state.
    public static func add(_ draft: AutomationDraft) throws {
        ensureLayout()
        guard !FileManager.default.fileExists(atPath: defURL(draft.name).path) else {
            throw EngineError.alreadyExists(draft.name)
        }
        try writeObject(draft.name, draft.addObject())
        writeAgent(draft.name, draft.agentPrompt)
        writeEnabledState(draft.name, draft.enabled)
        try syncOne(draft.name)
    }

    /// Ensure an internal SYSTEM loop exists (a `tool` on a cadence), is flagged
    /// `system` (hidden from the UI), and points at THIS binary. Idempotent, call
    /// on app launch. Creates it if missing, and repairs a stale command (e.g. one
    /// pinned to a dev build) so the scheduled run always uses the live binary.
    /// The owner never created it and can't lose it by deleting a UI row.
    public static func ensureSystemLoop(name: String, tool: String, everyMinutes: Int) {
        ensureLayout()
        let wantCmd = AutomationDraft.toolCommand(tool: tool, args: "")
        if var existing = rawObject(name) {
            let ok = (existing["command"] as? String) == wantCmd
                && (existing["system"] as? Bool ?? false)
                && (existing["notifyOnFail"] as? Bool ?? false)
            // A correct definition is not enough: a missing plist means launchd
            // never fires it, so resync in that case too (self-heal).
            guard !ok || !FileManager.default.fileExists(atPath: plistURL(name).path) else { return }
            existing["command"] = wantCmd
            existing["system"] = true
            existing["notifyOnFail"] = true
            try? writeObject(name, existing)
            try? syncOne(name)            // repoint the plist binary + reload
        } else {
            let draft = AutomationDraft(name: name,
                work: .tool(tool: tool, args: "", notifyOnFail: true),
                schedule: .interval(minutes: everyMinutes))
            var obj = draft.addObject()
            obj["system"] = true
            try? writeObject(name, obj)
            writeEnabledState(name, true)
            try? syncOne(name)
        }
    }

    /// Patch an existing loop, preserving unmodeled keys (client, dangerous,
    /// timeoutSeconds). Name and kind are immutable (rm + add to change them).
    /// The prompt is rewritten to AGENT.md; `enabled` stays a runtime concern.
    public static func edit(_ draft: AutomationDraft) throws {
        guard let existing = rawObject(draft.name) else { throw EngineError.noSuchLoop(draft.name) }
        try writeObject(draft.name, draft.applied(to: existing))
        writeAgent(draft.name, draft.agentPrompt)
        try syncOne(draft.name)
    }

    public static func remove(_ name: String) throws {
        guard FileManager.default.fileExists(atPath: defURL(name).path) else {
            throw EngineError.noSuchLoop(name)
        }
        unloadAgent(name)
        try? FileManager.default.removeItem(at: loopDir(name))                       // the whole folder
        try? FileManager.default.removeItem(at: plistURL(name))
        try? FileManager.default.removeItem(at: stateDir.appendingPathComponent("\(name).json"))
        // The runtime log is intentionally kept (audit trail).
    }

    /// Uninstall helper: bootout and delete every Alfos looper LaunchAgent plist
    /// (current and legacy label prefixes) in `launchAgentsDir`. Touches no other
    /// file and keeps the loop definitions. Returns the removed file names.
    public static func uninstallLaunchAgents() -> [String] {
        let fm = FileManager.default
        let dir = launchAgentsDir
        let names = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        var removed: [String] = []
        for file in names where file.hasSuffix(".plist")
            && (file.hasPrefix("\(launchdLabelPrefix).") || file.hasPrefix("\(legacyLaunchdLabelPrefix).")) {
            let url = dir.appendingPathComponent(file)
            _ = launchctl(["bootout", guiDomain, url.path])      // ignore "not loaded"
            if (try? fm.removeItem(at: url)) != nil { removed.append(file) }
        }
        return removed
    }

    public static func setEnabled(_ name: String, _ on: Bool) throws {
        guard FileManager.default.fileExists(atPath: defURL(name).path) else {
            throw EngineError.noSuchLoop(name)
        }
        writeEnabledState(name, on)        // per-machine, not in versioned loop.json
        try syncOne(name)
    }

    /// Regenerate the plist from JSON and (un)load the agent to match `enabled`.
    /// Port of bash `sync_one`.
    static func syncOne(_ name: String) throws {
        guard let automation = read(defURL(name)) else { throw EngineError.noSuchLoop(name) }
        if automation.enabled {
            try writePlist(for: automation)
            loadAgent(name)
        } else {
            // Paused: bootout AND remove the plist. A plist left in
            // ~/Library/LaunchAgents is auto-bootstrapped by launchd at every
            // login / reboot (it carries no `enabled` flag), silently resurrecting
            // a paused loop's scheduled job. No file → nothing to reload; enabling
            // regenerates it from JSON above. `runOnce` still gates defensively.
            unloadAgent(name)
            try? FileManager.default.removeItem(at: plistURL(name))
        }
    }

    /// Rebuild every launchd agent from JSON. Run once after the migration to
    /// repoint old plists (which still call `run-loop.sh`) at `alfos auto-run`.
    public static func syncAll() {
        for a in list() { try? syncOne(a.name) }
    }

    /// Re-sync every agent if its plist references a different `alfos` binary than
    /// the one we now resolve to, i.e. the app was moved/installed elsewhere, or
    /// migrated off the dev path. Cheap no-op when nothing moved (reads plists,
    /// rewrites only on mismatch). Call at cockpit launch.
    public static func resyncIfRelocated() {
        let currentBin = alfosBinaryForLaunchd
        var relocated = false
        for a in list() {
            guard let data = try? Data(contentsOf: plistURL(a.name)),
                  let obj = try? PropertyListSerialization.propertyList(
                      from: data, options: [], format: nil) as? [String: Any]
            else { continue }
            let bin = (obj["ProgramArguments"] as? [String])?.first
            let logPath = obj["StandardOutPath"] as? String
            let expectedLog = logsDir.appendingPathComponent("\(a.name).launchd.log").path
            // Repoint on a moved binary OR a stale runtime path (the 0.3.4 move of
            // logs from ~/.looper/logs to ~/alfos/.runtime/logs trips the latter).
            if bin != currentBin || logPath != expectedLog { relocated = true; break }
        }
        guard relocated else { return }
        // Re-sync everything EXCEPT a loop that's running right now: `loadAgent`
        // boots the launchd job out, which SIGTERMs an in-flight `auto-run` and
        // orphans the run (a restart during teardown leaves a successful run orphaned). A live run keeps its already-loaded binary; the
        // next idle sync (next launch, or a manual edit) repoints it.
        for a in list() where !a.running {
            try? syncOne(a.name)
        }
    }

    private static func writeObject(_ name: String, _ obj: [String: Any]) throws {
        try FileManager.default.createDirectory(at: loopDir(name), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: defURL(name), options: .atomic)
    }

    /// Write the agent prompt to AGENT.md, the single instruction source for the
    /// loop. No-op for a nil/empty prompt (script/tool loops have no AGENT.md).
    static func writeAgent(_ name: String, _ prompt: String?) {
        guard let prompt, !prompt.isEmpty else { return }
        try? FileManager.default.createDirectory(at: loopDir(name), withIntermediateDirectories: true)
        try? prompt.write(to: agentURL(name), atomically: true, encoding: .utf8)
    }

    /// Persist the per-machine `enabled` flag into the runtime state file, merging
    /// so it never clobbers lastRun/lastExit.
    static func writeEnabledState(_ name: String, _ on: Bool) {
        mergeState(name) { $0["enabled"] = on }
    }

    // MARK: Run now

    /// Fire a run NOW, fully detached, `auto-run` blocks for the whole run
    /// (minutes for an agent loop), so it must outlive the caller. nohup + &
    /// reparents it; the cockpit/CLI returns immediately.
    public static func runNow(_ name: String) throws {
        guard FileManager.default.fileExists(atPath: defURL(name).path) else {
            throw EngineError.noSuchLoop(name)
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        // `--force` overrides the pause gate: a human clicking "Run now" on a
        // paused loop deliberately wants a one-off run (launchd never passes it).
        p.arguments = ["-c", "nohup \(shellQuote(alfosBinaryForLaunchd)) auto-run \(shellQuote(name)) --force >/dev/null 2>&1 &"]
        try p.run()
        p.waitUntilExit()
    }

    // MARK: Live-run control (stop / attach)

    /// Interrupt the CURRENTLY running run (≠ disable, which pauses scheduling).
    /// Port of bash `cmd_stop`: kill the tmux session (writing the 143 marker so
    /// the supervisor wakes, records state and frees the lock), else signal the
    /// supervisor pid + its children.
    public static func stop(_ name: String) throws {
        guard FileManager.default.fileExists(atPath: defURL(name).path) else {
            throw EngineError.noSuchLoop(name)
        }
        if tmuxHasSession(name) {
            _ = tmux(["kill-session", "-t", name])
            // Killing the session also kills the inner script that would write the
            // done-marker, so write it ourselves (143 = SIGTERM convention), the
            // supervisor wakes, records state, frees the lock cleanly.
            try? Data("143".utf8).write(to: runDir.appendingPathComponent("\(name).done"))
            return
        }
        let pidFile = runDir.appendingPathComponent("\(name).lock.d/pid")
        if let pidStr = try? String(contentsOf: pidFile, encoding: .utf8),
           let pid = Int32(pidStr.trimmingCharacters(in: .whitespacesAndNewlines)),
           kill(pid, 0) == 0 {
            _ = run("/usr/bin/pkill", ["-P", String(pid)])   // children first
            kill(pid, SIGTERM)
            return
        }
        throw EngineError.notRunning(name)
    }

    /// Open the LIVE background run in a foreground terminal via `tmux attach`.
    /// Only meaningful while a headless agent run is active; otherwise tmux exits
    /// non-zero and the window stays so the user reads the hint. Terminal-agnostic:
    /// writes a tiny `.command` and opens it with the user's chosen terminal.
    public static func attach(_ name: String) throws {
        guard FileManager.default.fileExists(atPath: defURL(name).path) else {
            throw EngineError.noSuchLoop(name)
        }
        let cfg = HarnessConfig.load()
        let app = (cfg.terminalApp?.isEmpty == false) ? cfg.terminalApp! : "Terminal"
        let appKind = ((app as NSString).lastPathComponent as NSString)
            .deletingPathExtension.lowercased()

        var body = "#!/bin/bash\n"
        body += "export PATH=\"/opt/homebrew/bin:/usr/local/bin:$PATH\"\n"
        body += "TTY=\"$(tty)\"\n"
        // Attach to the tmux session hosting the headless run; on success (run was
        // live) close this window when it ends, else leave it (hint is readable).
        body += "if tmux -S \(shellQuote(tmuxSocket.path)) attach -t \(shellQuote(name)); then\n"
        body += closeSelfSnippet(appKind: appKind)
        body += "fi\n"

        let script = FileManager.default.temporaryDirectory
            .appendingPathComponent("alfos-attach-\(name).command")
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", app, script.path]
        try p.run()
        p.waitUntilExit()
    }

    /// AppleScript that closes the current terminal window (matched by `$TTY`)
    /// after the attach ends. Detached + slept so the shell has exited first → no
    /// "terminate?" prompt. Only Terminal/iTerm are scriptable; others no-op.
    private static func closeSelfSnippet(appKind: String) -> String {
        let tell: String
        switch appKind {
        case "terminal":
            tell = """
            tell application "Terminal"
              repeat with w in windows
                try
                  if tty of (selected tab of w) is t then close w saving no
                end try
              end repeat
            end tell
            """
        case "iterm", "iterm2":
            tell = """
            tell application "iTerm2"
              repeat with w in windows
                repeat with tb in tabs of w
                  repeat with s in sessions of tb
                    try
                      if tty of s is t then close w
                    end try
                  end repeat
                end repeat
              end repeat
            end tell
            """
        default:
            return "  :\n"   // unknown terminal: no-op, leave the window
        }
        return """
          ( sleep 1; /usr/bin/osascript - "$TTY" >/dev/null 2>&1 <<'OSA'
        on run argv
          set t to item 1 of argv
          \(tell)
        end run
        OSA
          ) &
        """ + "\n"
    }

    // MARK: tmux / process helpers

    static var tmuxPath: String? {
        for p in ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"] {
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    static func tmuxHasSession(_ name: String) -> Bool {
        tmux(["has-session", "-t", name]) == 0
    }

    /// Run tmux against the engine's socket; returns exit status (-1 if missing).
    @discardableResult
    static func tmux(_ args: [String]) -> Int32 {
        guard let tmuxPath else { return -1 }
        return run(tmuxPath, ["-S", tmuxSocket.path] + args)
    }

    /// Run a process to completion silencing output; returns exit status.
    @discardableResult
    static func run(_ launchPath: String, _ args: [String], cwd: URL? = nil,
                    env: [String: String]? = nil) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launchPath)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        if let env { p.environment = env }
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
