import Foundation

// Execute ONE loop run, the native port of `libexec/run-loop.sh`. Invoked by
// launchd (`alfos auto-run <name>`, the plist ProgramArguments) or manually
// (`auto.run` → `LooperEngine.runNow` → detached `alfos auto-run`).
//
// Two modes (per-loop `visible`):
//   visible=true  → open an iTerm2 window, pipe the prompt into the client; the
//                   agent SIGNALS completion via the sentinel ($LOOPER_DONE, written
//                   by `alfos auto-done`) and THIS supervisor closes the tab.
//   visible=false → headless. If tmux is present, host the run in a detached tmux
//                   session (real TUI, attachable); else a plain headless run that
//                   exits on stdin EOF.
// Completion is decoupled from termination via the sentinel, so the protocol is
// identical for any client (claude / codex / …). The agent never kills itself.
public enum LooperRunner {

    private enum Mode { case visible, bg }

    /// Clients that read the prompt on stdin get `cat prompt | client`. Grok takes
    /// it as a CLI arg instead, its `clientCmd` emits this sentinel where the prompt
    /// goes, and `writeInner` / `runClientHeadless` swap in the prompt-file content
    /// and skip the stdin pipe.
    static let promptSentinel = "@@LOOPER_PROMPT@@"

    @discardableResult
    public static func runOnce(name: String, force: Bool = false) -> Int32 {
        LooperEngine.ensureLayout()
        // Clean up any run a dead supervisor left orphaned (leaked lock + tmux +
        // stale state) before we try to acquire this loop's lock (leaked lock, idle tmux and stale state of a crashed run). Idempotent
        // and only ever touches locks whose owner PID is gone, never a live run.
        LooperEngine.reconcileOrphans()
        guard let obj = LooperEngine.rawObject(name) else {
            FileHandle.standardError.write(Data("looper: no such loop: \(name)\n".utf8))
            return 1
        }

        // --- read definition (all fields, incl. ones the Automation model omits) ---
        let homeDir = FileManager.default.homeDirectoryForCurrentUser.path
        // Prompt = AGENT.md (the single instruction source); a legacy inline
        // `prompt` in loop.json is the fallback for not-yet-migrated loops.
        let prompt = (try? String(contentsOf: LooperEngine.agentURL(name), encoding: .utf8))
            ?? (obj["prompt"] as? String) ?? ""
        let model = (obj["model"] as? String) ?? "opus"
        // Default working dir = the loop's own folder (where its JOURNAL.md lives);
        // attached loops override `cwd` to the project they serve.
        let cwd = (obj["cwd"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? LooperEngine.loopDir(name).path
        let timeoutS = (obj["timeoutSeconds"] as? Int) ?? 0
        let screen = obj["screen"] as? Int
        let visible = (obj["visible"] as? Bool) ?? true
        let effort = (obj["effort"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let kind = (obj["kind"] as? String) ?? "agent"
        let client = (obj["client"] as? String) ?? "claude"
        // Per-automation opt-in (JSON key kept as `dangerous` for existing loop files):
        // when true the client runs with its permission prompts and sandbox disabled.
        let unattendedBypass = (obj["dangerous"] as? Bool) ?? false
        // Extra directories the claude session may read/write without a prompt
        // (a vault, another repo). See LooperClaudeArgs.
        let addDirs = (obj["addDirs"] as? [String]) ?? []
        let command = obj["command"] as? String
        let notifyOnFail = (obj["notifyOnFail"] as? Bool) ?? false

        let log = LooperEngine.logURL(name)

        // PAUSE gate, enforced at the same execution choke point. `enabled` lives
        // in the per-machine runtime state file, NOT in the plist, and launchd
        // auto-bootstraps every plist in ~/Library/LaunchAgents at each login /
        // reboot, silently resurrecting a paused loop's scheduled job (the plist
        // file lingers after `unloadAgent`, carrying no enabled flag). Refuse a
        // paused loop here unless a human explicitly forced this run (cockpit
        // "Run now" → `auto-run … --force`). Return 0 so launchd doesn't read the
        // deliberate skip as a crash.
        if !force, LooperEngine.read(LooperEngine.defURL(name))?.enabled == false {
            append(log, "[\(tsLocal())] skip: '\(name)' is paused; launchd fired a stale / login-reloaded agent. Resume it in the cockpit to run.")
            return 0
        }

        // CONNECTIVITY gate + watchdog (agent loops only, script loops may do
        // local-only work and must run offline). An API-backed agent started with
        // no network just burns a run on connections that can't open, and a run
        // whose machine sleeps mid-flight resumes on stale sockets. Build ONE
        // monitor for the whole run: skip the START when offline (recording a
        // neutral "offline" outcome, return 0 so launchd doesn't back off), and
        // hand the monitor to `waitForMarker` so it can abort a run that later goes
        // offline or gets frozen by sleep.
        let net: LooperConnectivity? = (kind == "script") ? nil : LooperConnectivity()
        if let net, !net.waitForOnline(upTo: LooperConnectivity.graceOnStart) {
            append(log, "[\(tsLocal())] skip: offline, no network. Will retry at the next scheduled run.")
            writeState(name, LooperConnectivity.exitOffline)
            return 0
        }

        let doneMarker = LooperEngine.runDir.appendingPathComponent("\(name).done")
        let promptFile = LooperEngine.runDir.appendingPathComponent("\(name).prompt")
        let innerFile = LooperEngine.runDir.appendingPathComponent("\(name).run.sh")

        // launchd hands us a near-empty PATH, rebuild a usable one so the client
        // (node/claude/codex) AND `alfos auto-done` resolve. The running alfos
        // binary's directory goes first so `alfos` is a command in the inner shell.
        let alfosBin = Bundle.main.executablePath ?? LooperEngine.alfosBinaryForLaunchd
        let alfosDir = (alfosBin as NSString).deletingLastPathComponent
        var pathDirs = [alfosDir, "\(homeDir)/.local/bin", "\(homeDir)/bin",
                        "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin",
                        "/usr/sbin", "/sbin"]
        if let existing = ProcessInfo.processInfo.environment["PATH"] { pathDirs.append(existing) }
        let runPath = pathDirs.joined(separator: ":")

        // --- lock: skip if a previous run of THIS loop is still active ---
        // macOS has no flock(1), atomic mkdir with PID-based stale detection.
        let lockDir = LooperEngine.runDir.appendingPathComponent("\(name).lock.d")
        let pidFile = lockDir.appendingPathComponent("pid")
        let myPid = ProcessInfo.processInfo.processIdentifier
        do {
            try FileManager.default.createDirectory(at: lockDir, withIntermediateDirectories: false)
            try? Data("\(myPid)".utf8).write(to: pidFile)
        } catch {
            let old = (try? String(contentsOf: pidFile, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let old, let oldPid = Int32(old), kill(oldPid, 0) == 0 {
                append(log, "[\(tsLocal())] skip: previous run still active (pid \(old))")
                return 0
            }
            append(log, "[\(tsLocal())] stale lock (pid \(old ?? "?")) - taking over")
            try? Data("\(myPid)".utf8).write(to: pidFile)
        }
        defer {
            try? FileManager.default.removeItem(at: pidFile)
            try? FileManager.default.removeItem(at: lockDir)
        }
        try? FileManager.default.removeItem(at: doneMarker)
        rotateIfNeeded(log)   // cap the per-loop log before this run appends to it

        // ========================================================================
        // SCRIPT MODE, deterministic, no LLM. Run a shell command and exit.
        // ========================================================================
        if kind == "script" {
            guard let command, !command.isEmpty else {
                append(log, "[\(tsLocal())] script loop '\(name)' has no command - nothing to run")
                return 1
            }
            append(log, "===== looper: \(name) @ \(tsLocal()) (script) =====")
            let ec = runShell(command, cwd: cwd, path: runPath, log: log)
            append(log, "===== looper: \(name) done (exit \(ec)) =====")
            writeState(name, ec)
            if ec != 0 && notifyOnFail { notifyFail(name: name, ec: ec, log: log, alfos: alfosBin) }
            return 0
        }

        // --- agent mode: build the prompt file (prompt + completion contract) ---
        // The integration seam for the operator-feedback loop: prepend any
        // directives / verdicts / freshly-answered questions for THIS loop, so
        // every run sees the owner's decisions without depending on the agent to
        // poll a tool. Channel-agnostic, reads only the normalized FeedbackStore.
        let feedback = AskService.shared.injectionBlock(automation: name)
        let head = feedback.isEmpty ? "" : "\(feedback)\n\n"
        let endInstruction = completionInstruction(client: client)
        try? "\(head)\(prompt)\n\n\n\(endInstruction)\n".write(to: promptFile, atomically: true, encoding: .utf8)

        let sysDirective = "OPERATIONAL CONTEXT (looper): you are running as a scheduled, unsupervised session. When your task is done, signal it with the `alfos auto-done` command - the looper supervisor will close the session from the outside. Do not kill any process and do not close the window yourself."

        // Unattended permission posture for claude: auto mode + widened working
        // dirs + a hook that DENIES any remaining prompt instead of blocking on a
        // human who isn't there (see LooperClaudeArgs).
        let settingsFile = LooperEngine.runDir.appendingPathComponent("\(name).claude-settings.json")
        try? LooperClaudeArgs.unattendedSettingsJSON.write(to: settingsFile, atomically: true, encoding: .utf8)
        let perm = LooperClaudeArgs.permissionArgs(
            unattendedBypass: unattendedBypass, model: model, loopDir: LooperEngine.loopDir(name).path,
            cwd: cwd, addDirs: addDirs, settingsFile: settingsFile.path)

        func clientCmd(_ mode: Mode) -> [String] {
            switch client {
            case "codex":
                // Without the bypass flag codex keeps its default approval and sandbox
                // mode, so it may stop on a prompt no one answers (the trade-off of
                // leaving unattendedBypass off).
                var c = ["codex", "exec"]
                if unattendedBypass { c += ["--dangerously-bypass-approvals-and-sandbox"] }
                c += ["-C", cwd]
                if !(model.hasPrefix("claude-") || model.isEmpty) { c += ["--model", model] }
                c += ["-"]
                return c
            case "agy":
                // Antigravity (replaces the deprecated gemini-cli individual tier).
                // `--print` runs ONE prompt non-interactively from stdin and AUTO-EXITS.
                // Reliable but SILENT (no live render in the pane). Its interactive
                // `-i` TUI *does* render, but on the free Starter quota it throttles and
                // doesn't auto-complete, so it's unfit for unsupervised runs, we keep
                // the robust --print. --dangerously-skip-permissions (added only with
                // unattendedBypass) auto-approves every tool; without it agy may stop
                // on a prompt no one answers. --print-timeout aligns agy's self-kill with the supervisor
                // anti-stuck deadline (else cut at the 5-min default).
                let agyTimeout = timeoutS <= 0 ? 43200 : timeoutS
                var c = ["agy", "--print"]
                if unattendedBypass { c += ["--dangerously-skip-permissions"] }
                c += ["--print-timeout", "\(agyTimeout)s"]
                if !model.isEmpty { c += ["--model", model] }
                return c
            case "grok":
                // Grok (xAI). The headless `--single` streaming-json output proved
                // buggy, so drive the INTERACTIVE TUI: a positional prompt arg starts
                // a session that renders live in the pane (visible on attach).
                // --no-alt-screen keeps output inline for clean scrollback/capture;
                // --always-approve (added only with unattendedBypass) auto-approves
                // tools, otherwise grok may stop on a prompt no one answers; --cwd
                // sets the workdir. The
                // prompt is an ARG → sentinel (writeInner swaps it in, drops the stdin
                // pipe). REQUIRES `[hints] project_picker_disabled = true` in
                // ~/.grok/config.toml, else grok hangs on the project-directory picker
                // when launched from a non-project cwd. No --effort: grok's default
                // model rejects reasoningEffort (400). Like claude, interactive grok
                // does NOT auto-exit, the agent must run `alfos auto-done`, else the
                // supervisor's anti-stuck timeout releases the session.
                var c = ["grok", promptSentinel, "--no-alt-screen"]
                if unattendedBypass { c += ["--always-approve"] }
                c += ["--cwd", cwd]
                if !model.isEmpty { c += ["--model", model] }
                return c
            case "vibe":
                return LooperVibeArgs.command(
                    unattendedBypass: unattendedBypass, model: model, effort: effort,
                    loopDir: LooperEngine.loopDir(name).path, cwd: cwd, addDirs: addDirs,
                    timeout: timeoutS <= 0 ? 43200 : timeoutS)
            default:   // claude (+ unknown → claude)
                var c = ["claude", "--model", model] + perm
                if let effort { c += ["--effort", effort] }
                if mode == .visible { c += ["--append-system-prompt", sysDirective] }
                return c
            }
        }

        // Anti-stuck insurance only (NOT a work timeout): release after this many s.
        let effTimeout = timeoutS <= 0 ? 43200 : timeoutS

        // ========================================================================
        // BACKGROUND MODE, no window. tmux (attachable TUI) or plain headless.
        // ========================================================================
        if !visible {
            if LooperEngine.tmuxPath != nil {
                let ccmd = clientCmd(.visible)   // real TUI in the pane + sys directive
                writeInner(innerFile, name: name, cwd: cwd, path: runPath, client: client,
                           promptFile: promptFile, log: log, doneMarker: doneMarker, ccmd: ccmd)
                _ = LooperEngine.tmux(["kill-session", "-t", name])
                let inner = "exec bash \(sq(innerFile.path))"
                if LooperEngine.tmux(["new-session", "-d", "-s", name, "-x", "220", "-y", "50", inner]) == 0 {
                    append(log, "[\(tsLocal())] live run attachable: tmux -S \(LooperEngine.tmuxSocket.path) attach -t \(name)  (or: Alfos cockpit → Automations → Open live run)")
                    let ec = waitForMarker(doneMarker, timeout: effTimeout, net: net, log: log)
                    _ = LooperEngine.tmux(["kill-session", "-t", name])   // also tears the agent down on an offline abort
                    writeState(name, ec)
                    return 0
                }
                append(log, "[\(tsLocal())] tmux session failed - falling back to direct headless")
            }
            // Fallback: no tmux, plain headless, exits on EOF.
            let ccmd = clientCmd(.bg)
            append(log, "===== looper: \(name) @ \(tsLocal()) (background, client=\(client)) =====")
            let ec = runClientHeadless(ccmd, cwd: cwd, path: runPath, promptFile: promptFile,
                                       log: log, doneMarker: doneMarker, name: name)
            append(log, "===== looper: \(name) done (exit \(ec)) =====")
            writeState(name, ec)
            return 0
        }

        // ========================================================================
        // VISIBLE MODE, iTerm2 TUI window
        // ========================================================================
        var boundsClause = ""
        if let screen, let b = LooperScreens.bounds(index: screen) {
            boundsClause = "set bounds of newWindow to \(b)"
        }
        let ccmd = clientCmd(.visible)
        writeInner(innerFile, name: name, cwd: cwd, path: runPath, client: client,
                   promptFile: promptFile, log: log, doneMarker: doneMarker, ccmd: ccmd)

        let openScript = """
        tell application "iTerm2"
          activate
          set newWindow to (create window with default profile)
          \(boundsClause)
          tell current session of newWindow
            write text "exec bash \(innerFile.path)"
          end tell
          return id of current session of newWindow
        end tell
        """
        let sid = osascript(openScript).replacingOccurrences(of: "\n", with: "")
        append(log, "[\(tsLocal())] launched iTerm2 session \(sid)")

        let ec = waitForMarker(doneMarker, timeout: effTimeout, net: net, log: log)
        writeState(name, ec)

        if !sid.isEmpty {
            _ = osascript("""
            tell application "iTerm2"
              repeat with w in windows
                repeat with t in tabs of w
                  repeat with s in sessions of t
                    if (id of s) is "\(sid)" then
                      close t
                    end if
                  end repeat
                end repeat
              end repeat
            end tell
            """)
        }
        append(log, "[\(tsLocal())] run finished")
        return 0
    }

    // MARK: Completion

    /// How the agent ends its run. A print-only client exits by itself, and the
    /// done signal would close its session before the final answer is printed.
    static func completionInstruction(client: String) -> String {
        guard AgentClients.find(client).supportsLiveView else {
            return "When the task above is complete, end with a short final report: the session closes by itself. Only if the task failed, run `alfos auto-done 1` as your very last action. Do NOT kill any process."
        }
        return "When the task above is complete, signal it by running `alfos auto-done` (equivalent: printf 0 > \"$LOOPER_DONE\"). On partial failure, run `alfos auto-done 1`. Do NOT kill any process, do not close the window yourself, and do not sit waiting at the prompt: the looper supervisor sees the signal and closes the session from the outside."
    }

    /// Poll for the sentinel marker (written by `alfos auto-done` or the inner
    /// script's fallback). Deadline is anti-stuck insurance only → 124 if absent.
    ///
    /// When `net` is supplied (agent loops), the poll doubles as a connectivity
    /// watchdog: if the machine slept mid-run (a wall-clock gap far larger than
    /// the poll interval) or the network stays down for `offlineTicksToAbort`
    /// polls, it returns `exitOffline` early. The caller's existing teardown
    /// (kill the tmux session / close the iTerm tab) then kills the agent, whose
    /// API sockets are stale, the run re-fires clean at the next scheduled tick.
    /// A real completion signalled just before sleep is honored over the abort:
    /// the marker is re-checked after each wake before the abort fires.
    private static func waitForMarker(_ marker: URL, timeout: Int,
                                      net: LooperConnectivity? = nil,
                                      log: URL? = nil) -> Int32 {
        let deadline = Date().addingTimeInterval(Double(timeout + 120))
        var lastTick = Date()
        var offlineTicks = 0
        while !FileManager.default.fileExists(atPath: marker.path) && Date() < deadline {
            Thread.sleep(forTimeInterval: 2)
            let now = Date()
            let gap = now.timeIntervalSince(lastTick)
            lastTick = now
            // Honor a completion signalled just before the machine slept over an
            // abort, the marker may have appeared during the frozen interval.
            if FileManager.default.fileExists(atPath: marker.path) { break }
            guard let net else { continue }
            if LooperConnectivity.slept(gap: gap) {
                if let log { append(log, "[\(tsLocal())] abort: machine slept mid-run, API connections are stale. Retrying at the next scheduled run.") }
                return LooperConnectivity.exitOffline
            }
            if net.isOnline { offlineTicks = 0 }
            else {
                offlineTicks += 1
                if offlineTicks >= LooperConnectivity.offlineTicksToAbort {
                    if let log { append(log, "[\(tsLocal())] abort: network lost mid-run. Retrying at the next scheduled run.") }
                    return LooperConnectivity.exitOffline
                }
            }
        }
        guard FileManager.default.fileExists(atPath: marker.path) else { return 124 }
        let digits = ((try? String(contentsOf: marker, encoding: .utf8)) ?? "").filter(\.isNumber)
        return Int32(digits) ?? 1
    }

    // MARK: Process helpers

    /// Run `bash -c <command>` (script mode), output appended to the log.
    private static func runShell(_ command: String, cwd: String, path: String, log: URL) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", command]
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        p.environment = baseEnv(path: path)
        let h = appendHandle(log)
        if let h { p.standardOutput = h; p.standardError = h }
        do { try p.run() } catch { try? h?.close(); return -1 }
        p.waitUntilExit()
        try? h?.close()
        return p.terminationStatus
    }

    /// Plain headless client run: `cat promptfile | client` with output → log,
    /// LOOPER_DONE/LOOPER_RUN in the env so the agent's `alfos auto-done` works.
    private static func runClientHeadless(_ ccmd: [String], cwd: String, path: String,
                                          promptFile: URL, log: URL, doneMarker: URL,
                                          name: String) -> Int32 {
        guard !ccmd.isEmpty else { return -1 }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")   // resolve client on PATH
        // Arg-prompt clients (grok): substitute the sentinel with the prompt text and
        // do NOT pipe stdin; stdin clients get the prompt file on standardInput.
        let usesArgPrompt = ccmd.contains(promptSentinel)
        if usesArgPrompt {
            let prompt = (try? String(contentsOf: promptFile, encoding: .utf8)) ?? ""
            p.arguments = ccmd.map { $0 == promptSentinel ? prompt : $0 }
        } else {
            p.arguments = ccmd
        }
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        var env = baseEnv(path: path)
        env["LOOPER_DONE"] = doneMarker.path
        env["LOOPER_RUN"] = name
        p.environment = env
        if !usesArgPrompt, let stdin = try? FileHandle(forReadingFrom: promptFile) { p.standardInput = stdin }
        let h = appendHandle(log)
        if let h { p.standardOutput = h; p.standardError = h }
        do { try p.run() } catch { try? h?.close(); return -1 }
        p.waitUntilExit()
        try? h?.close()
        return p.terminationStatus
    }

    /// Write the inner bash script run inside iTerm2 / tmux (own file → no quote
    /// hell). Mirrors run-loop.sh: header → `cat prompt | client` → fallback marker.
    private static func writeInner(_ url: URL, name: String, cwd: String, path: String,
                                   client: String, promptFile: URL, log: URL,
                                   doneMarker: URL, ccmd: [String]) {
        let body = innerScript(name: name, cwd: cwd, path: path, client: client, promptFile: promptFile,
                               log: log, doneMarker: doneMarker, ccmd: ccmd)
        try? body.write(to: url, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    static func innerScript(name: String, cwd: String, path: String, client: String, promptFile: URL,
                            log: URL, doneMarker: URL, ccmd: [String]) -> String {
        let ccmdQ = ccmd.map(sq).joined(separator: " ")
        // `cat prompt | client` with the client's stdout going STRAIGHT to the pane
        // (a TTY), the agent renders its live TUI in the tmux/iTerm session, so an
        // attach shows the run in real time. NO `tee`: piping the client's stdout
        // flips it to non-interactive and the pane stays blank (the 0.3.13 tee
        // regression). The log keeps the header + exit line; the live session IS the
        // transcript.
        // Print-only clients (agy, vibe) have no TUI to break and no transcript once
        // the session closes, so their output does go to the log.
        // Arg-prompt clients (grok): swap the sentinel for the prompt-file content
        // and run WITHOUT the stdin pipe; stdin clients keep `cat prompt | client`.
        let sentQ = sq(promptSentinel)
        let runLine = ccmdQ.contains(sentQ)
            ? ccmdQ.replacingOccurrences(of: sentQ, with: "\"$(cat \(sq(promptFile.path)))\"")
            : "cat \(sq(promptFile.path)) | \(ccmdQ)"
        let capture = AgentClients.find(client).supportsLiveView ? "" : " 2>&1 | tee -a \(sq(log.path))"
        return """
        #!/bin/bash
        export PATH=\(sq(path))
        export LOOPER_DONE=\(sq(doneMarker.path))
        export LOOPER_RUN=\(sq(name))
        cd \(sq(cwd))
        echo "===== looper: \(name) @ $(date '+%F %T') (client=\(client)) =====" >> \(sq(log.path))
        set -o pipefail
        \(runLine)\(capture)
        ec=$?
        echo "===== looper: \(name) done (exit $ec) =====" >> \(sq(log.path))
        [ -f \(sq(doneMarker.path)) ] || printf '%s' "$ec" > \(sq(doneMarker.path))

        """
    }

    /// Email the owner the tail of the log on a script failure (`--notify-on-fail`).
    private static func notifyFail(name: String, ec: Int32, log: URL, alfos: String) {
        let tailf = LooperEngine.runDir.appendingPathComponent("\(name).failtail.txt")
        let tail = lastLines(log, 40)
        let body = "The script loop \"\(name)\" failed (exit \(ec)).\n\nLast lines of the log:\n\n\(tail)\n"
        try? body.write(to: tailf, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: alfos)
        p.arguments = ["run", "mail.notify",
                       "subject=[looper] \(name) failed (exit \(ec))",
                       "body-file=\(tailf.path)"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    private static func osascript(_ script: String) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        inPipe.fileHandleForWriting.write(Data(script.utf8))
        try? inPipe.fileHandleForWriting.close()
        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: State + small utilities

    /// Record the run outcome, MERGING into the existing state so the per-machine
    /// `enabled` flag (also stored here) survives a run.
    private static func writeState(_ name: String, _ ec: Int32) {
        LooperEngine.mergeState(name) {
            $0["lastRun"] = LooperEngine.isoUTC()
            $0["lastExit"] = Int(ec)
        }
    }

    private static func baseEnv(path: String) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = path
        return env
    }

    private static func append(_ url: URL, _ line: String) {
        guard let h = appendHandle(url) else { return }
        h.write(Data((line + "\n").utf8))
        try? h.close()
    }

    private static func appendHandle(_ url: URL) -> FileHandle? {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let h = try? FileHandle(forWritingTo: url)
        h?.seekToEndOfFile()
        return h
    }

    /// Per-loop log cap: when `<name>.log` exceeds `logMaxBytes`, roll it once to
    /// `<name>.log.1` (single generation, overwriting the previous roll) and start
    /// fresh. Called once at run start so a chatty agent can't grow logs unbounded.
    private static let logMaxBytes: UInt64 = 1_048_576   // 1 MB
    private static func rotateIfNeeded(_ url: URL) {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? UInt64, size > logMaxBytes else { return }
        let rolled = url.appendingPathExtension("1")     // <name>.log.1
        try? fm.removeItem(at: rolled)
        try? fm.moveItem(at: url, to: rolled)
    }

    private static func lastLines(_ url: URL, _ n: Int) -> String {
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return s.split(separator: "\n", omittingEmptySubsequences: false).suffix(n).joined(separator: "\n")
    }

    private static func sq(_ s: String) -> String { LooperEngine.shellQuote(s) }

    private static func tsLocal() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: Date())
    }
}
