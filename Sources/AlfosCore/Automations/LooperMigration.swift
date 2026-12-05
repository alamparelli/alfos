import Foundation

extension LooperEngine {

    /// One-shot migration of launchd agents from the pre-0.4.0 label prefix
    /// (`legacyLaunchdLabelPrefix`) to the current one (`launchdLabelPrefix`).
    ///
    /// Scans `launchAgentsDir` for `<legacyPrefix>.<name>.plist`. For each one the
    /// legacy agent is booted out and its plist removed; if a loop definition named
    /// `<name>` exists, `syncOne` then rewrites the plist under the new label and
    /// bootstraps it. A loop that is running right now is skipped (booting it out
    /// would SIGTERM the supervisor) and retried at the next app launch.
    ///
    /// Idempotent without any sentinel file: once the legacy plists are gone, a
    /// second call finds nothing and does nothing. Only files matching the legacy
    /// pattern are ever touched.
    ///
    /// Environment guard: when `ALFOS_HOME` or `ALFOS_LAUNCH_AGENTS_DIR` is set
    /// (tests, sandboxed runs) the call is a no-op, so it can never act on a
    /// relocated store. `force` disables only that guard and exists for tests.
    public static func migrateLegacyLabels(force: Bool = false) {
        let env = ProcessInfo.processInfo.environment
        if !force, env["ALFOS_HOME"] != nil || env["ALFOS_LAUNCH_AGENTS_DIR"] != nil { return }

        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: launchAgentsDir, includingPropertiesForKeys: nil) else { return }

        let head = legacyLaunchdLabelPrefix + "."
        let tail = ".plist"
        for plist in entries {
            let file = plist.lastPathComponent
            guard file.hasPrefix(head), file.hasSuffix(tail),
                  file.count > head.count + tail.count else { continue }
            let name = String(file.dropFirst(head.count).dropLast(tail.count))

            let hasDefinition = fm.fileExists(atPath: defURL(name).path)
            if hasDefinition, isRunning(name) { continue }   // retried at next launch

            _ = launchctl(["bootout", guiDomain, plist.path])   // ignore "not loaded"
            try? fm.removeItem(at: plist)
            if hasDefinition { try? syncOne(name) }
        }
    }

    /// True while a run of `name` is in flight: a live tmux session, or a live pid
    /// in the mkdir-lock (same detection as `stop(_:)`).
    private static func isRunning(_ name: String) -> Bool {
        if tmuxHasSession(name) { return true }
        let pidFile = runDir.appendingPathComponent("\(name).lock.d/pid")
        guard let pidStr = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = Int32(pidStr.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return false }
        return kill(pid, 0) == 0
    }
}
