import Foundation

// `auto.*`, the agent surface over the looper automations engine, exposed
// like every other harness tool (CLI `alfos run auto.…` + MCP `auto_…`), so
// an agent CREATING or MUTATING an automation is policy-gated and audited
// like any other action. The engine itself (launchd firing runs) stays fully
// independent of policy/approval, these tools only manage its store.
//
// Effects: reads are .read; enable/disable/run are .create (they act on an
// automation the owner already accepted, so they run immediately in Guarded);
// add/edit/rm are .destructive (they queue for approval in Guarded, and the
// approval card previews the full definition).

public enum AutomationTools {

    public static let all: [Tool] = [list, log, add, edit, enable, disable, runNow, remove]

    /// Native tools validate in `build` and return an empty script.
    private static func native(_ requiredKeys: [String]) -> ([String: String]) throws -> (script: String, argv: [String]) {
        { a in
            for k in requiredKeys {
                guard let v = a[k], !v.isEmpty else { throw ToolError.missingArg(k) }
            }
            return ("", [])
        }
    }

    private static func find(_ name: String) throws -> Automation {
        guard let a = LooperEngine.list().first(where: { $0.name == name }) else {
            throw ToolError.badArg("no automation named '\(name)' (see auto.list)")
        }
        return a
    }

    public static let list = Tool(
        id: "auto.list",
        summary: "List the scheduled automations (looper engine): name, kind (agent|script|tool), enabled, schedule, last run + exit. Read-only. No args.",
        effect: .read,
        build: { _ in ("", []) },
        nativeRun: { _ in
            let autos = LooperEngine.list()
            guard !autos.isEmpty else { return "(no automations - auto.add to create one)" }
            let fmt = ISO8601DateFormatter()
            return autos.map { a in
                let status: String
                if a.running { status = "running" }
                else if let ok = a.lastRunOK {
                    status = (ok ? "ok" : "FAILED(exit \(a.lastExit ?? -1))")
                        + (a.lastRun.map { " @ \(fmt.string(from: $0))" } ?? "")
                } else { status = "never ran" }
                let flag = a.enabled ? " " : "✗"
                let mode = a.kind == .agent ? (a.visible ? "agent/window" : "agent/bg") : a.kind.rawValue
                let sys = a.isSystem ? " [sys]" : ""
                return "\(a.name)\(sys) \(flag) [\(mode)] \(a.schedule.display)  \(status)  - \(a.workSummary.prefix(80))"
            }.joined(separator: "\n")
        }
    )

    public static let log = Tool(
        id: "auto.log",
        summary: "Tail an automation's log (name, [lines=80]). Read-only.",
        effect: .read,
        build: native(["name"]),
        nativeRun: { a in
            let name = a["name"]!
            _ = try find(name)
            let url = LooperEngine.logURL(name)
            guard let content = try? String(contentsOf: url, encoding: .utf8) else {
                return "(no log yet for '\(name)')"
            }
            let n = Int(a["lines"] ?? "") ?? 80
            return content.split(separator: "\n", omittingEmptySubsequences: false)
                .suffix(n).joined(separator: "\n")
        }
    )

    /// Defining what runs unattended is an authority grant: a `script` is raw
    /// shell that launchd runs later without re-entering the policy gate, and
    /// `bypass=true` runs the agent client with its prompts and sandbox
    /// disabled. So `auto.add` is `.destructive`: it waits for approval in
    /// Guarded (YOLO still runs it, Panic already asks), and the approval card
    /// shows the complete definition (see `previewAdd`).
    public static let add = Tool(
        id: "auto.add",
        summary: "Create an automation (queues for approval, like auto.rm, so the human sees the full definition before it exists). Args: name, schedule (one of: every=MINUTES | at=HH:MM daily | hours=8,12,16 | weekday=mon [at=HH:MM] weekly, day name or 0-7 with 0/7=Sun), and ONE work kind - agent: prompt= [client=claude|codex|agy|grok|vibe, default claude] [model=sonnet|opus, alias resolved to the latest by the CLI] [effort=low|medium|high|xhigh|max] [background=true] [screen=N] · script: command= [notifyOnFail=true] · tool: tool=<harness tool id> [args=\"k=v k=v\"] [notifyOnFail=true]. Common: [cwd=DIR] [dirs=DIR1,DIR2 - extra directories a claude or vibe agent may read/write without a permission prompt, e.g. a vault; an unattended run auto-DENIES any other prompt] [disabled=true]. Agent only: [bypass=true - let the agent run with its client's permission prompts and sandbox disabled; unsafe, default false, shown on the approval card]. Runs via launchd even when the cockpit is closed.",
        effect: .destructive,
        build: native(["name"]),
        nativeRun: { a in
            let draft = try draftFrom(a, name: a["name"]!)
            try LooperEngine.add(draft)
            return "✅ automation '\(draft.name)' created - \(draft.schedule.display)"
        },
        preview: previewAdd
    )

    /// Changing an accepted automation (its command, prompt, client, dirs, cwd or
    /// bypass flag) is the same authority grant as defining one, so `auto.edit`
    /// is `.destructive` too. The approval card lists each changed field as
    /// before and after (see `previewEdit`).
    public static let edit = Tool(
        id: "auto.edit",
        summary: "Edit an automation (same args as auto.add; name and kind are fixed - rm + add to change them). Only pass what changes; schedule args replace the schedule. Queues for approval, like auto.rm, so the human sees each changed field before it applies. Agent only: [bypass=true - let the agent run with its client's permission prompts and sandbox disabled; unsafe, default false, shown on the approval card].",
        effect: .destructive,
        build: native(["name"]),
        nativeRun: { a in
            let existing = try find(a["name"]!)
            let draft = try draftFrom(a, name: existing.name, existing: existing)
            try LooperEngine.edit(draft)
            return "✅ automation '\(existing.name)' updated"
        },
        preview: previewEdit
    )

    public static let enable = Tool(
        id: "auto.enable",
        summary: "Enable an automation (name).",
        effect: .create,
        build: native(["name"]),
        nativeRun: { a in
            _ = try find(a["name"]!)
            try LooperEngine.setEnabled(a["name"]!, true)
            return "✅ '\(a["name"]!)' enabled"
        }
    )

    public static let disable = Tool(
        id: "auto.disable",
        summary: "Disable an automation without deleting it (name).",
        effect: .create,
        build: native(["name"]),
        nativeRun: { a in
            _ = try find(a["name"]!)
            try LooperEngine.setEnabled(a["name"]!, false)
            return "✅ '\(a["name"]!)' disabled"
        }
    )

    public static let runNow = Tool(
        id: "auto.run",
        summary: "Trigger an automation NOW, detached (name) - returns immediately; follow with auto.log.",
        effect: .create,
        build: native(["name"]),
        nativeRun: { a in
            _ = try find(a["name"]!)
            try LooperEngine.runNow(a["name"]!)
            return "▶ '\(a["name"]!)' started - auto.log name=\(a["name"]!) to follow"
        }
    )

    public static let remove = Tool(
        id: "auto.rm",
        summary: "Delete an automation and its launchd agent (name). Irreversible -> approval.",
        effect: .destructive,
        build: native(["name"]),
        nativeRun: { a in
            try LooperEngine.remove(a["name"]!)
            return "🗑 '\(a["name"]!)' removed"
        },
        preview: { a in
            guard let name = a["name"],
                  let auto = LooperEngine.list().first(where: { $0.name == name }) else { return nil }
            return "\(auto.kind.rawValue) automation, \(auto.schedule.display) - \(auto.workSummary.prefix(60))"
        }
    )

    // MARK: approval previews (full definition, never truncated)

    /// What the human approves for `auto.add`: kind, schedule and the complete
    /// work. nil only if the args do not parse (the error surfaces at run time).
    private static func previewAdd(_ a: [String: String]) -> String? {
        guard let name = a["name"], let draft = try? draftFrom(a, name: name) else { return nil }
        return (["Create automation '\(draft.name)' (\(kindLabel(draft.work)))",
                 "schedule: \(draft.schedule.display)"] + definitionLines(draft)).joined(separator: "\n")
    }

    /// What the human approves for `auto.edit`: only the fields that change,
    /// each as before and after. nil if the automation or the args are invalid.
    private static func previewEdit(_ a: [String: String]) -> String? {
        guard let name = a["name"], let existing = try? find(name),
              let draft = try? draftFrom(a, name: name, existing: existing) else { return nil }
        let changes = changedFields(from: existing, to: draft)
        guard !changes.isEmpty else { return "Edit automation '\(name)': no field changes" }
        let body = changes.map { "\($0.label)\n  before: \($0.before)\n  after: \($0.after)" }
        return (["Edit automation '\(name)' (\(existing.kind.rawValue))"] + body).joined(separator: "\n")
    }

    private static func kindLabel(_ work: AutomationDraft.Work) -> String {
        switch work {
        case .agent: return "agent"
        case .script: return "script"
        case .tool: return "tool"
        }
    }

    private static func onOff(_ b: Bool) -> String { b ? "ON" : "off" }

    /// The lines after the header and schedule for `previewAdd`: the whole
    /// command, tool call or prompt, plus every flag that widens what runs.
    private static func definitionLines(_ d: AutomationDraft) -> [String] {
        var lines: [String] = []
        switch d.work {
        case .script(let command, let notify):
            lines.append("notifyOnFail: \(onOff(notify))")
            lines.append("command:\n\(command)")
        case .tool(let tool, let args, let notify):
            lines.append("notifyOnFail: \(onOff(notify))")
            lines.append("tool: \(tool)\nargs: \(args.isEmpty ? "(none)" : args)")
        case .agent(let prompt, let model, let client, let effort, let visible, _):
            lines.append("client: \(client), model: \(model), effort: \(effort ?? "default")")
            lines.append(d.unattendedBypass
                ? "bypass: ON (the client runs with its permission prompts and sandbox disabled)"
                : "bypass: off")
            lines.append("window: \(visible ? "visible" : "background")")
            lines.append("prompt:\n\(prompt)")
        }
        if let cwd = d.cwd, !cwd.isEmpty { lines.append("cwd: \(cwd)") }
        if !d.addDirs.isEmpty { lines.append("dirs: \(d.addDirs.joined(separator: ", "))") }
        if !d.enabled { lines.append("starts disabled") }
        return lines
    }

    /// Fields whose stored value differs from what `auto.edit` will write.
    /// `enabled` is not listed: `LooperEngine.edit` does not apply it.
    private static func changedFields(from e: Automation, to d: AutomationDraft)
        -> [(label: String, before: String, after: String)] {
        var rows: [(label: String, before: String, after: String)] = []
        func note(_ label: String, _ before: String, _ after: String) {
            if before != after { rows.append((label, before, after)) }
        }
        note("schedule", e.schedule.display, d.schedule.display)
        switch d.work {
        case .script(let command, let notify):
            // A tool automation is stored as a script, so an untouched one comes
            // back here with its stored command, which `workSummary` renders as a tool call.
            let unchangedTool = e.kind == .tool && command == e.command
            note(unchangedTool ? "tool" : "command", e.kind == .tool ? e.workSummary : (e.command ?? ""),
                 unchangedTool ? e.workSummary : command)
            note("notifyOnFail", onOff(e.notifyOnFail), onOff(notify))
        case .tool(let tool, let args, let notify):
            note("tool", e.workSummary, args.isEmpty ? tool : "\(tool) \(args)")
            note("notifyOnFail", onOff(e.notifyOnFail), onOff(notify))
        case .agent(let prompt, let model, let client, let effort, let visible, let screen):
            note("prompt", e.prompt ?? "", prompt)
            note("client", e.client, client)
            note("model", e.model ?? "default", model)
            note("effort", e.effort ?? "default", effort ?? "default")
            note("bypass", onOff(e.unattendedBypass), onOff(d.unattendedBypass))
            note("window", e.visible ? "visible" : "background", visible ? "visible" : "background")
            note("screen", e.screen.map(String.init) ?? "default", screen.map(String.init) ?? "default")
        }
        note("cwd", e.cwd ?? "(none)", d.cwd ?? "(none)")
        note("dirs", e.addDirs.isEmpty ? "(none)" : e.addDirs.joined(separator: ", "),
             d.addDirs.isEmpty ? "(none)" : d.addDirs.joined(separator: ", "))
        return rows
    }

    // MARK: arg parsing shared by add/edit

    // Internal, not private: a pure arg → AutomationDraft parser with no side
    // effects, so AutomationToolsTests can exercise it directly (e.g. the
    // everyMinutes alias, which auto.add did not recognise) without going through LooperEngine's filesystem.
    static func draftFrom(_ a: [String: String], name: String,
                                  existing: Automation? = nil) throws -> AutomationDraft {
        let schedule: Automation.Schedule
        if let wdRaw = a["weekday"] ?? a["on"] {           // weekly cadence, which auto.add lacked
            guard let wd = Automation.Schedule.parseWeekday(wdRaw) else {
                throw ToolError.badArg("weekday= / on= must be a day (mon…sun) or 0-7 (0/7=Sun)")
            }
            let (h, m) = try a["at"].map(parseHHMM) ?? (9, 0)   // at= optional, default 09:00
            schedule = .weekly(weekday: wd, hour: h, minute: m)
        } else if let every = a["every"] ?? a["everyMinutes"] {   // everyMinutes: common misfire, an alias auto.add did not recognise
            guard let m = Int(every), m > 0 else { throw ToolError.badArg("every= must be minutes > 0") }
            schedule = .interval(minutes: m)
        } else if let at = a["at"] {
            let (h, m) = try parseHHMM(at)
            schedule = .calendar(hour: h, minute: m)
        } else if let hours = a["hours"] {
            guard let hs = Automation.Schedule.parseHours(hours) else {
                throw ToolError.badArg("hours= must be a comma list of 0-23")
            }
            schedule = .hours(hs, minute: 0)
        } else if let existing {
            schedule = existing.schedule
        } else {
            throw ToolError.missingArg("schedule: every=15 | at=09:30 | hours=8,12,16 | weekday=mon")
        }

        // Kind is immutable on edit (the engine has no kind-switch path).
        if let existing {
            if existing.kind == .agent, a["command"] != nil || a["tool"] != nil {
                throw ToolError.badArg("'\(existing.name)' is an agent automation - rm + add to change its kind")
            }
            if existing.kind != .agent, a["prompt"] != nil {
                throw ToolError.badArg("'\(existing.name)' is a \(existing.kind.rawValue) automation - rm + add to change its kind")
            }
        }

        let work: AutomationDraft.Work
        if let tool = a["tool"] {
            work = .tool(tool: tool, args: a["args"] ?? "",
                         notifyOnFail: bool(a["notifyOnFail"]) ?? existing?.notifyOnFail ?? false)
        } else if let command = a["command"] {
            work = .script(command: command,
                           notifyOnFail: bool(a["notifyOnFail"]) ?? existing?.notifyOnFail ?? false)
        } else if let prompt = a["prompt"] ?? existing?.prompt {
            // Visible by default like the CLI; background=true → headless.
            let visible: Bool
            if let bg = bool(a["background"]) { visible = !bg }
            else { visible = existing?.visible ?? true }
            let client = a["client"] ?? existing?.client ?? "claude"
            guard Automation.supportedClients.contains(client) else {
                throw ToolError.badArg("client must be one of \(Automation.supportedClients.joined(separator: ", "))")
            }
            work = .agent(prompt: prompt,
                          // A model id only means something to its own client.
                          model: a["model"] ?? (existing?.client == client ? existing?.model : nil)
                              ?? AgentClients.find(client).defaultModel ?? "",
                          client: client,
                          effort: a["effort"] ?? existing?.effort,
                          visible: visible,
                          screen: Int(a["screen"] ?? "") ?? existing?.screen)
        } else if let existing, existing.kind != .agent, let command = existing.command {
            // Editing a script/tool loop without changing its command.
            work = .script(command: command,
                           notifyOnFail: bool(a["notifyOnFail"]) ?? existing.notifyOnFail)
        } else {
            throw ToolError.missingArg("work: prompt= | command= | tool=")
        }

        return AutomationDraft(name: name, work: work, schedule: schedule,
                               cwd: a["cwd"] ?? existing?.cwd,
                               addDirs: a["dirs"].map(AutomationDraft.parseDirs) ?? existing?.addDirs ?? [],
                               unattendedBypass: bool(a["bypass"]) ?? existing?.unattendedBypass ?? false,
                               enabled: !(bool(a["disabled"]) ?? false))
    }

    private static func bool(_ s: String?) -> Bool? {
        guard let s else { return nil }
        return ["true", "1", "yes"].contains(s.lowercased())
    }

    /// Parse `HH:MM` into a validated (hour 0-23, minute 0-59). Shared by the
    /// `at=` (daily) and `weekday=`+`at=` (weekly, the cadence auto.add lacked) schedule branches.
    private static func parseHHMM(_ raw: String) throws -> (Int, Int) {
        let parts = raw.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]),
              (0...23).contains(h), (0...59).contains(m) else {
            throw ToolError.badArg("at= must be HH:MM")
        }
        return (h, m)
    }
}
