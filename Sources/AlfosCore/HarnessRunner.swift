import Foundation

/// The one place a tool call turns into an effect. The `alfos` CLI, the menu-bar
/// cockpit, and the `alfos-mcp` shim ALL route through here so the guardrails:
/// YOLO gate, approval queue, audit trail, behave identically no matter which
/// surface an agent (or human) came in through. The MCP shim must not be able to
/// do anything the CLI can't.
public enum HarnessRunner {
    /// What happened to a `run(...)` call. Callers format this for their surface
    /// (CLI prints + exit codes, MCP `tools/call` content blocks).
    public enum Result: Sendable {
        case executed(output: String)
        case pending(id: String, preview: String?)
        case error(String)
    }

    /// Build + execute a tool *now*, applying its transform. Native tools
    /// (`Tool.nativeRun`, e.g. EventKit `cal.find`) bypass osascript. This is the
    /// low-level path used once a decision to run has been made, directly by the
    /// approval side (cockpit/CLI `approve`), and internally by `run(...)`.
    /// Does NOT audit (the caller owns the journal entry, with its own actor).
    public static func executeBuilt(_ tool: Tool, args: [String: String]) -> (ok: Bool, output: String, error: String) {
        do {
            if let native = tool.nativeRun {
                let raw = try native(args)
                return (true, tool.transform.map { $0(raw) } ?? raw, "")
            }
            let built = try tool.build(args)
            let r = OSAScript.run(built.script, built.argv)
            guard r.ok else { return (false, "", r.error) }
            return (true, tool.transform.map { $0(r.output) } ?? r.output, "")
        } catch {
            return (false, "", "\(error)")
        }
    }

    /// The full decision: validate → (destructive & not YOLO) queue for human
    /// approval, else execute immediately. Journals every outcome under `actor`
    /// ("cli" / "mcp"). `configDir` selects the shared data dir (audit DB +
    /// pending queue + config), pass `ConfigDir.url` for the production location.
    public static func run(_ tool: Tool, args: [String: String], actor: String, configDir: URL) -> Result {
        // Audit goes through the shared AuditLog (single source of truth); the
        // pending queue still uses `configDir`. `extra` carries the impact/result
        // so the Audit tab's disclosure can show WHAT happened, not just the args.
        func audit(_ outcome: String, _ reason: String?, extra: [String: String] = [:]) {
            let details = extra.isEmpty ? args : args.merging(extra) { _, new in new }
            AuditLog.shared.log(actor: actor, action: tool.id, details: details, outcome: outcome, reason: reason)
        }

        // Validate up front: `build` throws on a missing required arg (native
        // tools validate here too and return an empty script).
        do { _ = try tool.build(args) } catch { return .error("\(error)") }

        // The ONE policy decision (slider + rules): deny-floor → rules → slider.
        // Same call from every surface, so cockpit/CLI/MCP/third-party agents all
        // obey the human's posture, none can exceed it, and a deny-rule blocks
        // even under YOLO.
        let cfg = HarnessConfig.load()
        let outcome = ActionPolicy.evaluate(
            toolID: tool.id, effect: tool.effect, args: args,
            mode: cfg.autonomyMode, rules: RuleStore.shared.all(),
            mutationsToday: AuditLog.shared.mutationsToday(), dailyCap: cfg.dailyMutationCap)

        switch outcome.decision {
        case .deny:
            // A rule forbids this action, refuse outright (no queue), recorded.
            audit("denied", outcome.reason)
            return .error("blocked by deny-rule (\(outcome.ruleID ?? "?"))")

        case .ask:
            let store = PendingStore(configDir: configDir)
            let pid = String(UUID().uuidString.prefix(8))
            let summary = PendingDigest.summary(toolID: tool.id, args: args)
            // Read-only blast-radius preview, computed now so the human sees it
            // on the approval card before deciding.
            let preview = tool.preview?(args)
            do {
                try store.add(PendingAction(id: pid, tool: tool.id, args: args, summary: summary,
                                            createdAt: Timestamps.now(), preview: preview))
            } catch {
                return .error("could not save pending: \(error)")
            }
            audit("pending_approval", outcome.reason == "policy_\(cfg.autonomyMode.rawValue)" ? "needs_approval" : outcome.reason,
                  extra: preview.map { ["impact": $0] } ?? [:])
            return .pending(id: pid, preview: preview)

        case .auto:
            // Record WHY it ran (read / slider posture / rule_allow / yolo) so the
            // audit trail, and the daily mutation cap, can tell them apart.
            let r = executeBuilt(tool, args: args)
            if r.ok {
                // A scheduled no-op poller (e.g. ask.harvest with no new replies)
                // opts out of the executed-audit so it can't flood the trail.
                if tool.auditAutoRun?(r.output) ?? true {
                    audit("executed", outcome.reason, extra: ["result": auditPreview(r.output)])
                }
            } else {
                audit("error", r.error)
            }
            return r.ok ? .executed(output: r.output) : .error(r.error)
        }
    }

    /// Bound a tool's output for storage in the audit `details` (the trail records
    /// what happened, not the full payload, read tools can return a lot).
    public static func auditPreview(_ s: String, max: Int = 500) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count <= max ? t : String(t.prefix(max)) + "..."
    }
}
