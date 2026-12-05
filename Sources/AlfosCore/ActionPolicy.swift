import Foundation

/// How much autonomy the human has granted the agent, the global default the
/// policy applies before any per-rule exception. Replaces the old `yoloMode`
/// boolean: one switch couldn't express the middle ground where low-stakes
/// creations flow but destructive actions still wait.
///
/// Ordered by autonomy (`rank`): an agent may only ever LOWER autonomy (move the
/// slider left); raising it (Guarded, YOLO) is a human-only decision made in
/// the cockpit. See `HarnessConfig.requestAutonomyFromAgent`.
public enum AutonomyMode: String, Codable, Sendable, CaseIterable {
    /// Lock everything that touches the world: every create AND destructive
    /// action waits for approval. Only reads run.
    case panic
    /// The daily driver (default): low-stakes creations (a draft, a reminder,
    /// an event) run immediately; destructive actions still wait, unless an
    /// allow-rule says otherwise (A.2).
    case guarded
    /// Full access: every action runs immediately, audit-only.
    case yolo

    /// Higher = more autonomy. The ratchet the human-only rule enforces.
    public var rank: Int {
        switch self {
        case .panic:    return 0
        case .guarded: return 1
        case .yolo:     return 2
        }
    }

    public var displayName: String {
        switch self {
        case .panic:    return "Panic"
        case .guarded: return "Guarded"
        case .yolo:     return "YOLO"
        }
    }

    /// One-line description of what runs without asking, for the cockpit + CLI.
    public var blurb: String {
        switch self {
        case .panic:    return "Locks everything - every change waits for approval. Only reads run."
        case .guarded: return "Creations (draft, reminder, event...) run; destructive actions wait."
        case .yolo:     return "Full access - every action runs immediately, audit-only."
        }
    }
}

/// The single decision point: given a tool's `Effect` and the current
/// `AutonomyMode`, does the action run now (`.auto`) or wait for human approval
/// (`.ask`)?
///
/// A.1 is the **slider only**, deny/allow rules arrive in A.2, so there is no
/// `deny` outcome yet (the deny-floor is a seam the rules table will fill).
/// Every surface (cockpit, CLI, MCP, third-party agents) routes through
/// `HarnessRunner`, which calls this, so the same posture holds everywhere and
/// an external agent can never exceed the human's setting.
public enum ActionPolicy {
    public enum Decision: Sendable, Equatable { case auto, ask, deny }

    /// The result of a full evaluation: the decision plus *why* (the matching
    /// rule, if any, and an audit reason string).
    public struct Outcome: Sendable, Equatable {
        public let decision: Decision
        public let ruleID: String?
        public let reason: String
        public init(_ decision: Decision, ruleID: String? = nil, reason: String) {
            self.decision = decision; self.ruleID = ruleID; self.reason = reason
        }
    }

    /// Slider-only decision (A.1), no rules. Used by the cockpit legend to show
    /// the bare posture. The matrix:
    /// ```
    ///             read   create   destructive
    ///   Panic     auto    ask        ask
    ///   Guarded  auto    auto       ask
    ///   YOLO      auto    auto       auto
    /// ```
    public static func evaluate(effect: Effect, mode: AutonomyMode) -> Decision {
        switch effect {
        case .read:        return .auto
        case .create:      return mode == .panic ? .ask : .auto
        case .destructive: return mode == .yolo ? .auto : .ask
        }
    }

    /// The full decision (A.2): deny-floor → rules → slider default.
    ///
    /// Precedence:
    /// 1. **deny-floor**, any matching `deny` rule wins at EVERY mode, even YOLO,
    ///    even on reads. This is what makes YOLO acceptable.
    /// 2. reads run (no deny matched).
    /// 3. YOLO runs everything (allow-rules moot).
    /// 4. in **Guarded only**, the most specific matching `allow`/`ask` rule
    ///    applies (allow → auto, bounded by `dailyCap`; ask → ask). Allow-rules
    ///    are suspended in Panic.
    /// 5. otherwise the slider default (create: panic→ask else auto; destructive→ask).
    public static func evaluate(toolID: String, effect: Effect, args: [String: String],
                                mode: AutonomyMode, rules: [PolicyRule],
                                mutationsToday: Int = 0, dailyCap: Int = .max) -> Outcome {
        let matching = rules.filter { $0.matches(toolID: toolID, args: args) }

        // 1. deny-floor, absolute, every mode.
        if let deny = matching.filter({ $0.decision == .deny })
            .max(by: { $0.specificity < $1.specificity }) {
            return Outcome(.deny, ruleID: deny.id, reason: "rule_deny:\(deny.id)")
        }

        // 2. reads run.
        if effect == .read { return Outcome(.auto, reason: "read") }

        // 3. YOLO runs everything (deny already handled).
        if mode == .yolo { return Outcome(.auto, reason: "yolo_auto") }

        // 4. allow/ask rules, Guarded only (suspended in Panic, moot in YOLO).
        if mode == .guarded {
            let overrides = matching.filter { $0.decision == .allow || $0.decision == .ask }
            if let top = overrides.max(by: { $0.specificity < $1.specificity }) {
                if top.decision == .ask { return Outcome(.ask, ruleID: top.id, reason: "rule_ask:\(top.id)") }
                // allow → auto, bounded by the daily mutation cap.
                if mutationsToday >= dailyCap { return Outcome(.ask, ruleID: top.id, reason: "cap_reached") }
                return Outcome(.auto, ruleID: top.id, reason: "rule_allow:\(top.id)")
            }
        }

        // 5. slider default.
        let bare = evaluate(effect: effect, mode: mode)   // .auto or .ask here
        return Outcome(bare, reason: "policy_\(mode.rawValue)")
    }
}
