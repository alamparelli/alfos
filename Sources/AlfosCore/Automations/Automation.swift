import Foundation

// The automations ENGINE is "looper": scheduled prompts/scripts that launchd
// fires locally when the Mac is on. Historically a separate bash CLI; now ported
// fully into Alfos (this module + `LooperEngine`/`LooperRunner`), so there is one
// app, one build, no `~/bin/looper` install. The engine stays deliberately
// independent of the harness's policy / approval / audit machinery: it only knows
// "when" and "how to launch". A `tool` automation re-enters the policy at RUN time
// (it runs `alfos run <tool>`), like any other agent call.

/// One scheduled automation, as stored by the engine in `<home>/automations/<name>/loop.json`.
public struct Automation: Identifiable, Equatable, Sendable {
    /// `agent` runs a Claude Code (or codex) session; `script` runs a bash command
    /// with no LLM; `tool` is presentation sugar, a script whose command is
    /// `… alfos run <tool> …`, i.e. a harness tool on a cadence (its run re-enters
    /// the policy like any other agent call).
    public enum Kind: String, Sendable { case agent, script, tool }

    /// Agent CLIs the engine knows how to launch, see `AgentClients` catalog.
    public static var supportedClients: [String] { AgentClients.ids }

    public enum Schedule: Equatable, Sendable {
        case interval(minutes: Int)
        case calendar(hour: Int, minute: Int)
        case hours([Int], minute: Int)
        /// One fixed day of the week + time. `weekday` is launchd's `Weekday`
        /// convention: 0 (and 7) = Sunday, 1 = Monday … 6 = Saturday. Stored
        /// normalized to 0…6. NOTE (automations must tolerate a laptop that is not on 24/7): launchd runs a missed calendar slot once
        /// on wake if the Mac was ASLEEP, but SKIPS it entirely if the Mac was OFF
        /// at the slot, a weekly job misses the whole week, unlike a daily one that
        /// self-heals next morning. For a must-run weekly cadence on a non-24/7 Mac,
        /// a daily job with an in-prompt day-guard is more robust.
        case weekly(weekday: Int, hour: Int, minute: Int)

        public var display: String {
            switch self {
            case .interval(let m):
                if m % 1440 == 0 { let d = m / 1440; return d == 1 ? "daily" : "every \(d)d" }
                if m % 60 == 0 { return "every \(m / 60)h" }
                return "every \(m)m"
            case .calendar(let h, let m):
                return String(format: "daily %d:%02d", h, m)
            case .hours(let hs, _):
                return "at " + hs.map(String.init).joined(separator: ",") + "h"
            case .weekly(let wd, let h, let m):
                return String(format: "%@ %d:%02d", Self.weekdayName(wd), h, m)
            }
        }

        /// Parse a comma-separated `hours` string into validated 0-23 hours, or
        /// nil if empty / any value is out of range. Shared by `auto.add`/`auto.edit`
        /// and the Settings editor so the rule lives in one place.
        public static func parseHours(_ raw: String) -> [Int]? {
            let hs = raw.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard !hs.isEmpty, hs.allSatisfy({ (0...23).contains($0) }) else { return nil }
            return hs
        }

        /// Short label for a launchd Weekday value (0/7 = Sun … 6 = Sat).
        public static func weekdayName(_ wd: Int) -> String {
            ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][((wd % 7) + 7) % 7]
        }

        /// Parse a weekday from a day NAME (mon/monday…) or a 0-7 INT (launchd:
        /// 0/7 = Sun, 1 = Mon … 6 = Sat). Returns the normalized 0…6 value, or nil
        /// if unrecognized. Shared by `auto.add`/`auto.edit` and the Settings editor.
        public static func parseWeekday(_ raw: String) -> Int? {
            let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
            let byName: [String: Int] = [
                "sun": 0, "sunday": 0, "mon": 1, "monday": 1, "tue": 2, "tues": 2, "tuesday": 2,
                "wed": 3, "weds": 3, "wednesday": 3, "thu": 4, "thur": 4, "thurs": 4, "thursday": 4,
                "fri": 5, "friday": 5, "sat": 6, "saturday": 6,
            ]
            if let wd = byName[s] { return wd }
            if let n = Int(s), (0...7).contains(n) { return n % 7 }
            return nil
        }
    }

    public var name: String
    public var kind: Kind
    public var prompt: String?
    public var command: String?
    public var model: String?
    /// Agent loops only: which CLI runs the prompt, `claude`, `codex`, `gemini`.
    /// Defaults to `claude`; other kinds ignore it.
    public var client: String
    public var effort: String?
    public var cwd: String?
    /// Agent loops (claude) only: extra directories the session may touch without
    /// a permission prompt, e.g. an Obsidian vault it reads on every run.
    public var addDirs: [String] = []
    /// Agent loops only: run the client with its permission prompts and sandbox
    /// disabled. Unsafe opt-in, default false. Stored as `dangerous` in loop.json.
    public var unattendedBypass: Bool = false
    public var schedule: Schedule
    /// Agent loops only: visible iTerm2 window (true) vs headless (false).
    public var visible: Bool
    public var screen: Int?
    public var notifyOnFail: Bool
    public var enabled: Bool
    /// Internal plumbing loop (e.g. the feedback `ask-harvest`), not something the
    /// user created. Hidden from the Automations UI; still listed by `auto.list`
    /// (the CLI/admin surface) and managed like any other loop by the engine.
    public var isSystem: Bool = false

    // Engine-observed state (run/ lock + state/<name>.json), not config.
    public var running: Bool
    public var lastRun: Date?
    public var lastExit: Int?

    public var id: String { name }

    /// Three-valued outcome of the last run, so a user/supervisor STOP reads as a
    /// neutral state instead of a red failure. An agent loop ends when its session
    /// is torn down, SIGTERM (143) / SIGKILL (137), whether it ran headless or in
    /// a window, so that's a stop, not a crash (the old check only forgave it for
    /// visible loops, which showed a stopped headless loop as an error). Script /
    /// tool loops have no supervisor teardown, so for them any nonzero exit is a
    /// real failure. `nil` = never ran.
    public enum RunOutcome: Sendable { case ok, stopped, offline, failed }

    public var lastOutcome: RunOutcome? {
        guard let ec = lastExit else { return nil }
        if ec == 0 { return .ok }
        // Offline skip/abort (the machine slept or lost the network mid-run):
        // a transient, retry-next-tick condition for agent loops, not a crash.
        if kind == .agent && ec == LooperConnectivity.exitOffline { return .offline }
        if kind == .agent && (ec == 143 || ec == 137) { return .stopped }
        return .failed
    }

    /// Did the last run avoid failure? `nil` = never ran. A stop counts as OK (it
    /// isn't a failure), so it never lights the attention dot. UI that must tell a
    /// stop apart from a clean success reads `lastOutcome` directly.
    public var lastRunOK: Bool? {
        lastOutcome.map { $0 != .failed }
    }

    /// One-line "what runs" for list rows: the tool call, the command, or the
    /// start of the prompt.
    public var workSummary: String {
        switch kind {
        case .tool:   return command.map { Self.stripAlfosRunPrefix($0) } ?? ""
        case .script: return command ?? ""
        case .agent:  return prompt.map { $0.replacingOccurrences(of: "\n", with: " ") } ?? ""
        }
    }

    public static func stripAlfosRunPrefix(_ cmd: String) -> String {
        guard let range = cmd.range(of: " run ") else { return cmd }
        return String(cmd[range.upperBound...])
    }

    /// A readable, de-marked-down excerpt for hover tooltips, keeps line breaks
    /// (unlike `workSummary`), strips heading/list/emphasis markers and collapses
    /// blank runs, capped in length. For scripts/tools it's just the command.
    public var previewText: String {
        switch kind {
        case .tool, .script: return workSummary
        case .agent:         return Self.cleanExcerpt(prompt ?? "", maxChars: 600)
        }
    }

    /// Strip the noisiest markdown so a prompt reads as plain prose in a tooltip.
    public static func cleanExcerpt(_ md: String, maxChars: Int) -> String {
        var lines: [String] = []
        for raw in md.components(separatedBy: "\n") {
            var l = raw.trimmingCharacters(in: .whitespaces)
            if l.isEmpty {
                if lines.last?.isEmpty == false { lines.append("") }   // collapse blank runs
                continue
            }
            l = String(l.drop(while: { $0 == "#" || $0 == ">" }))      // headings / quotes
                .trimmingCharacters(in: .whitespaces)
            for bullet in ["- ", "* ", "+ "] where l.hasPrefix(bullet) { l = "• " + l.dropFirst(2); break }
            l = l.replacingOccurrences(of: "**", with: "")
                 .replacingOccurrences(of: "`", with: "")
            lines.append(l)
        }
        var out = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if out.count > maxChars {
            out = String(out.prefix(maxChars)).trimmingCharacters(in: .whitespaces) + "..."
        }
        return out
    }
}
