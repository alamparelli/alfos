import Foundation

/// Editable form of an automation: what the Settings editor and the `auto.add` /
/// `auto.edit` tools collect. Serializes to the loop JSON the engine stores in
/// `<home>/automations/<name>/loop.json`, the SAME schema the old bash `looper
/// add/edit` wrote, so existing loops and observers (`read()`) are unaffected.
public struct AutomationDraft: Sendable {
    public enum Work: Sendable {
        case agent(prompt: String, model: String, client: String, effort: String?, visible: Bool, screen: Int?)
        case script(command: String, notifyOnFail: Bool)
        /// Harness tool on a cadence, materialized as a script running
        /// `alfos run <tool> <args>`; the run re-enters the policy.
        case tool(tool: String, args: String, notifyOnFail: Bool)
    }

    public var name: String
    public var work: Work
    public var schedule: Automation.Schedule
    public var cwd: String?
    /// Extra directories a claude session may touch without a permission prompt
    /// (see `LooperClaudeArgs`). Stored tilde-expanded; empty → key omitted.
    public var addDirs: [String]
    /// Agent work only: run the client with its permission prompts and sandbox
    /// disabled. Unsafe opt-in, default false. Serialized as `dangerous` in loop.json.
    public var unattendedBypass: Bool
    public var enabled: Bool

    public init(name: String, work: Work, schedule: Automation.Schedule,
                cwd: String? = nil, addDirs: [String] = [], unattendedBypass: Bool = false,
                enabled: Bool = true) {
        self.name = name
        self.work = work
        self.schedule = schedule
        self.cwd = cwd
        self.addDirs = addDirs
        self.unattendedBypass = unattendedBypass
        self.enabled = enabled
    }

    /// Parse the user-facing comma list (`dirs=~/Brain,~/Dev/x`) into clean paths.
    public static func parseDirs(_ raw: String) -> [String] {
        raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The prompt for an agent loop. The engine writes it to the loop's AGENT.md
    /// (the single instruction source); it is NOT stored in loop.json. nil for
    /// script/tool loops.
    public var agentPrompt: String? {
        if case let .agent(prompt, _, _, _, _, _) = work { return prompt }
        return nil
    }

    /// Engine-side command string for the tool kind. `alfos` must be absolute.
    /// launchd hands runs a bare PATH.
    public static func toolCommand(tool: String, args: String) -> String {
        let base = "\(LooperEngine.shellQuote(LooperEngine.alfosBinaryForLaunchd)) run \(tool)"
        let a = args.trimmingCharacters(in: .whitespaces)
        return a.isEmpty ? base : "\(base) \(a)"
    }

    // MARK: JSON

    private var scheduleObject: [String: Any] {
        switch schedule {
        case .interval(let m):        return ["type": "interval", "everyMinutes": m]
        case .calendar(let h, let m): return ["type": "calendar", "hour": h, "minute": m]
        case .hours(let hs, let m):   return ["type": "hours", "hours": hs, "minute": m]
        case .weekly(let wd, let h, let m):
            return ["type": "weekly", "weekday": wd, "hour": h, "minute": m]
        }
    }

    private var expandedCwd: String? {
        guard let cwd, !cwd.isEmpty else { return nil }
        return (cwd as NSString).expandingTildeInPath
    }

    private var expandedAddDirs: [String] {
        addDirs.map { ($0.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath }
            .filter { !$0.isEmpty }
    }

    /// Fresh loop object for `add` (new loop). Mirrors the bash `cmd_add` schema;
    /// null-valued keys are stripped. Defaults match the bash CLI: client=claude,
    /// timeoutSeconds=0, `dangerous` written only when the bypass is on (agent loops).
    public func addObject() -> [String: Any] {
        // loop.json = portable config only. The prompt lives in AGENT.md and the
        // `enabled` flag in per-machine runtime state, both written by the engine.
        var o: [String: Any] = [
            "name": name,
            "schedule": scheduleObject,
            // Portable creation stamp (metadata only).
            "createdAt": Date().timeIntervalSince1970,
        ]
        if let expandedCwd { o["cwd"] = expandedCwd }
        if !expandedAddDirs.isEmpty { o["addDirs"] = expandedAddDirs }
        switch work {
        case .agent(_, let model, let client, let effort, let visible, let screen):
            o["model"] = model
            o["client"] = client
            o["timeoutSeconds"] = 0
            o["visible"] = visible
            if let effort, !effort.isEmpty { o["effort"] = effort }
            if let screen { o["screen"] = screen }
            if unattendedBypass { o["dangerous"] = true }
        case .script(let command, let notify):
            o["kind"] = "script"
            o["command"] = command
            o["timeoutSeconds"] = 0
            o["notifyOnFail"] = notify
        case .tool(let tool, let toolArgs, let notify):
            o["kind"] = "script"
            o["command"] = Self.toolCommand(tool: tool, args: toolArgs)
            o["timeoutSeconds"] = 0
            o["notifyOnFail"] = notify
        }
        return o
    }

    /// Overlay this draft's EDITABLE fields onto an existing loop object for
    /// `edit`. Preserves keys the draft doesn't model (client-side
    /// extras such as timeoutSeconds, system), the bash `edit` patched fields individually
    /// via jq, never rewrote the whole object. Name and kind are immutable.
    public func applied(to existing: [String: Any]) -> [String: Any] {
        var o = existing
        o["schedule"] = scheduleObject
        o.removeValue(forKey: "prompt")     // migrated out to AGENT.md
        o.removeValue(forKey: "enabled")    // migrated out to runtime state
        if let expandedCwd { o["cwd"] = expandedCwd }
        if expandedAddDirs.isEmpty { o.removeValue(forKey: "addDirs") } else { o["addDirs"] = expandedAddDirs }
        switch work {
        case .agent(_, let model, let client, let effort, let visible, let screen):
            o["model"] = model
            o["client"] = client
            o["visible"] = visible
            if let effort, !effort.isEmpty { o["effort"] = effort } else { o.removeValue(forKey: "effort") }
            if let screen { o["screen"] = screen }
            if unattendedBypass { o["dangerous"] = true } else { o.removeValue(forKey: "dangerous") }
        case .script(let command, let notify):
            o["command"] = command
            o["notifyOnFail"] = notify
        case .tool(let tool, let toolArgs, let notify):
            o["command"] = Self.toolCommand(tool: tool, args: toolArgs)
            o["notifyOnFail"] = notify
        }
        return o
    }
}
