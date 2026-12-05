import Foundation

/// Permission posture of an UNATTENDED `claude` session launched by the looper.
///
/// A scheduled run has nobody in front of it, so a Claude Code permission prompt
/// can never be answered in time: it either blocks until the anti-stuck timeout
/// or lands as a push notification on the owner's phone (Claude Code 2.1.257+
/// added a prompt before the first file read outside the working directories,
/// which made every loop reading a vault or another repo stall for hours). The
/// looper therefore decides once, for every loop, what a prompt becomes:
///
///  • `--permission-mode auto` keeps the classifier as a safety net (destructive
///    git, exfiltration...).
///  • `--add-dir` widens the "working directories" to the loop's own folder plus
///    any `addDirs` the owner declared, so those reads never prompt at all.
///  • a `PermissionRequest` hook (passed via `--settings`) answers any remaining
///    prompt with an immediate DENY and a message telling the agent why, so it
///    routes around instead of hanging. `--permission-prompts none` would do the
///    same but only applies to `--print`, and the looper runs the live TUI.
///
/// `unattendedBypass` (stored as `dangerous: true` in the loop file) is an explicit
/// per-automation opt-in that short-circuits all of this with
/// `--dangerously-skip-permissions`: nothing prompts, nothing is classified. It is
/// the ONLY way that flag is emitted: no model name implies it.
enum LooperClaudeArgs {

    /// Message the agent sees in place of a permission dialog.
    static let denyMessage = "Permission prompt auto-denied: this is an unattended Alfos automation, nobody can answer prompts. Do not retry the same action. Use a safer method, or note in your final report that the owner must add the directory to this automation's addDirs (or lower the action's risk)."

    /// Claude Code settings overlay: one `PermissionRequest` hook that denies.
    /// `printf` keeps it dependency-free (no jq, no helper binary on PATH).
    static var unattendedSettingsJSON: String {
        let decision: [String: Any] = [
            "hookSpecificOutput": [
                "hookEventName": "PermissionRequest",
                "decision": ["behavior": "deny", "message": denyMessage],
            ],
        ]
        let decisionJSON = String(data: try! JSONSerialization.data(withJSONObject: decision), encoding: .utf8)!
        let settings: [String: Any] = [
            "hooks": [
                "PermissionRequest": [[
                    "hooks": [["type": "command", "command": "printf '%s' \(LooperEngine.shellQuote(decisionJSON))"]],
                ]],
            ],
        ]
        return String(data: try! JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys]), encoding: .utf8)!
    }

    /// Permission-related `claude` arguments for one run. `settingsFile` is where
    /// the caller wrote `unattendedSettingsJSON` (only referenced when not bypassing).
    /// `model` does not influence the posture: every model, haiku included, gets the
    /// settings-file posture unless `unattendedBypass` is set.
    static func permissionArgs(unattendedBypass: Bool, model: String, loopDir: String, cwd: String,
                               addDirs: [String], settingsFile: String) -> [String] {
        if unattendedBypass { return ["--dangerously-skip-permissions"] }
        var args = ["--permission-mode", "auto", "--settings", settingsFile]
        for dir in extraDirs(loopDir: loopDir, cwd: cwd, addDirs: addDirs) {
            args += ["--add-dir", dir]
        }
        return args
    }

    /// Directories to widen the session to: the loop's own folder (JOURNAL.md,
    /// state) when the run's cwd is elsewhere, then the owner's `addDirs`,
    /// tilde-expanded, de-duplicated, never the cwd itself.
    static func extraDirs(loopDir: String, cwd: String, addDirs: [String]) -> [String] {
        var seen: Set<String> = [cwd]
        var out: [String] = []
        for raw in [loopDir] + addDirs {
            let dir = (raw.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
            guard !dir.isEmpty, !seen.contains(dir) else { continue }
            seen.insert(dir)
            out.append(dir)
        }
        return out
    }
}
