import Foundation

// Startup / pre-run reconciliation of orphaned loop runs (a successful run orphaned by an app restart during teardown).
//
// ALL teardown, tmux kill, lock release (a `defer`), state write, lives in the
// blocking supervisor and only runs on normal completion, while the detached
// tmux session and the mkdir-lock outlive it. If a launchd bootout (typically
// `resyncIfRelocated` after a Sparkle update, or any launchd reload) SIGTERMs the
// supervisor in the `.done` -> teardown window, the `defer` never fires: the lock
// leaks, an orphan tmux/client survives (idle, burning tokens), and `lastRun`
// stays stale even though the run succeeded. Nothing self-heals it until the
// loop's NEXT scheduled run. This sweep does, immediately and idempotently.
extension LooperEngine {

    /// Repair runs left orphaned by a supervisor that died before teardown. Safe to
    /// call repeatedly (app launch AND the top of every `runOnce`): it acts ONLY on
    /// a lock whose owner PID is dead, never on a live run.
    public static func reconcileOrphans() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: runDir, includingPropertiesForKeys: nil) else { return }

        for lockDir in entries where lockDir.lastPathComponent.hasSuffix(".lock.d") {
            let name = String(lockDir.lastPathComponent.dropLast(".lock.d".count))
            guard !name.isEmpty else { continue }

            // Live owner PID -> a genuine in-flight run. Leave everything untouched.
            let pidFile = lockDir.appendingPathComponent("pid")
            if let pidStr = try? String(contentsOf: pidFile, encoding: .utf8),
               let pid = Int32(pidStr.trimmingCharacters(in: .whitespacesAndNewlines)),
               kill(pid, 0) == 0 {
                continue
            }

            // Orphan: the supervisor is gone. Reap any residual tmux session (which
            // also kills its idle client), recover the outcome if the run had
            // already signalled done, then free the leaked lock.
            _ = tmux(["kill-session", "-t", name])

            let doneMarker = runDir.appendingPathComponent("\(name).done")
            if fm.fileExists(atPath: doneMarker.path) {
                let ec = doneExit(doneMarker)
                let when = ((try? fm.attributesOfItem(atPath: doneMarker.path))?[.modificationDate] as? Date) ?? Date()
                mergeState(name) {
                    $0["lastRun"] = isoUTC(when)
                    $0["lastExit"] = ec
                }
                try? fm.removeItem(at: doneMarker)
            }
            try? fm.removeItem(at: lockDir)
            note(name, "reconciled orphaned run (supervisor gone before teardown): reaped tmux + freed lock")
        }
    }

    /// Exit code stamped into a `.done` marker (`alfos auto-done <ec>` or the inner
    /// script fallback). Mirrors `LooperRunner.waitForMarker`'s digit parse.
    private static func doneExit(_ marker: URL) -> Int {
        let digits = ((try? String(contentsOf: marker, encoding: .utf8)) ?? "").filter(\.isNumber)
        return Int(digits) ?? 1
    }

    /// Append a reconciliation note to the loop's log (the run's audit trail).
    private static func note(_ name: String, _ msg: String) {
        let url = logURL(name)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        h.seekToEndOfFile()
        h.write(Data(("[" + isoUTC() + "] " + msg + "\n").utf8))
        try? h.close()
    }
}
