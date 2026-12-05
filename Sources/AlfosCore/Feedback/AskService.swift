import Foundation

/// The coordinator for the operator-feedback loop, the dedicated class that
/// resolves the channel choice (LLM per-call `channel=` OR the configured
/// default), writes the unified `FeedbackStore`, and delegates transport to the
/// chosen `AskChannel`. The tools and the cockpit call THIS; nothing else touches
/// the channels directly.
public final class AskService: @unchecked Sendable {
    public static let shared = AskService()
    private let store: FeedbackStore
    public init(store: FeedbackStore = .shared) { self.store = store }

    /// An automation asks the owner a question (fire-and-forget). Resolves the
    /// channel, persists the question, pushes it. The answer comes back later
    /// through `harvest` / the cockpit and is injected into the asking loop's
    /// next run. `automation` defaults to the firing loop (`$LOOPER_RUN`).
    @discardableResult
    public func ask(text: String, channel channelArg: String? = nil,
                    automation: String? = nil, expiresHours: Int? = nil,
                    source: String = "automation") throws -> String {
        let channel = AskChannels.make(channelArg ?? Self.defaultChannelId())
        let auto = automation ?? ProcessInfo.processInfo.environment["LOOPER_RUN"]
        let expiresAt = expiresHours.map { Timestamps.iso8601(Date().addingTimeInterval(Double($0) * 3600)) }
        var q = FeedbackItem(kind: .question, text: text, automation: auto,
                             channel: channel.id, expiresAt: expiresAt, source: source)
        if let handle = try channel.deliver(q) { q.handle = handle }
        store.add(q)
        let scope = auto.map { " for '\($0)'" } ?? ""
        return "question #\(q.id) asked via \(channel.displayName)\(scope) - the answer will come back on the next run"
    }

    /// Record the human's answer to a question (cockpit card / `ask.answer`).
    @discardableResult
    public func answer(id: String, text: String) -> Bool { store.answer(id: id, text) }

    /// Author a standing directive the HUMAN gives the loops (free-form guidance,
    /// no reply expected). Re-injected every run until it expires.
    @discardableResult
    public func directive(_ text: String, automation: String? = nil,
                          expiresHours: Int? = nil, source: String = "conversation") -> String {
        let expiresAt = expiresHours.map { Timestamps.iso8601(Date().addingTimeInterval(Double($0) * 3600)) }
        let item = FeedbackItem(kind: .directive, text: text, automation: automation,
                                expiresAt: expiresAt, source: source)
        store.add(item)
        return "directive recorded (#\(item.id))"
    }

    /// Auto-captured cockpit verdict (a reject/dismiss is signal, not just audit).
    /// Given a default TTL so recent corrections stay in front of the loops while
    /// old ones age out of the injected block (it must not grow without bound).
    public func recordVerdict(_ text: String, automation: String? = nil, expiresHours: Int = 168) {
        let expiresAt = Timestamps.iso8601(Date().addingTimeInterval(Double(expiresHours) * 3600))
        store.add(FeedbackItem(kind: .verdict, text: text, automation: automation,
                               expiresAt: expiresAt, source: "cockpit"))
    }

    /// Poll every async channel for replies to its open questions and record them.
    /// Idempotent, safe to schedule as a `tool` automation (`every=5`).
    @discardableResult
    public func harvestAll() -> Int {
        var n = 0
        for channel in AskChannels.all where channel.needsHarvest {
            let open = store.openQuestions(channel: channel.id)
            guard !open.isEmpty else { continue }
            for (id, ans) in channel.harvest(open: open) where store.answer(id: id, ans) {
                n += 1
                // Answer is safely stored → declutter the control thread (mail
                // archives/deletes the [alfos#id] mails, others no-op).
                if let q = open.first(where: { $0.id == id }) { channel.cleanup(q) }
            }
        }
        store.gc()   // self-prune: the scheduled harvester is also the GC tick
        return n
    }

    /// The block prepended to a loop's prompt (the integration seam). Aggregates
    /// directives + verdicts + freshly answered questions for `automation`,
    /// regardless of which channel carried them, and stamps answers as delivered
    /// so they're injected only once. Returns "" when nothing is pending.
    public func injectionBlock(automation: String) -> String {
        let items = store.pendingInjection(automation: automation)
        guard !items.isEmpty else { return "" }
        let lines = items.map(\.injectionLine).joined(separator: "\n")
        store.markInjected(ids: items.filter { $0.kind == .question }.map(\.id))
        return """
        === DECISIONS / ANSWERS FROM YOUR OPERATOR ===
        Honor these instructions. To ask the operator a question: `alfos run ask text="..."`.
        \(lines)
        =============================================
        """
    }

    /// Read-only inspection (`ask.answers`), does NOT consume; for a human or a
    /// loop that wants to pull the current state without affecting delivery.
    public func summary(automation: String?) -> String {
        let items = store.recent(automation: automation, limit: 30)
        guard !items.isEmpty else { return "(no operator feedback pending)" }
        return items.map { item in
            switch item.kind {
            case .question where item.answer == nil:
                return "#\(item.id) [pending · \(item.channel ?? "?")] \"\(item.text.prefix(80))\""
            default:
                return item.injectionLine
            }
        }.joined(separator: "\n")
    }

    /// Remove a feedback item (housekeeping, `feedback.rm`).
    public func remove(id: String) { store.remove(id: id) }

    /// Default channel: the human's standing preference (Settings), else the
    /// factory default. The LLM can always override per-call with `channel=`.
    private static func defaultChannelId() -> String {
        let configured = HarnessConfig.load().askChannel
        return configured.isEmpty ? AskChannels.defaultId : configured
    }
}
