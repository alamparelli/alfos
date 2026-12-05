import Foundation

/// One user/learned exception layered on top of the autonomy slider. The slider
/// is the default posture; rules are the per-sender / per-tool overrides. A rule
/// matches an action (a tool id + its args) and votes `allow` / `deny` / `ask`.
///
/// Precedence (see `ActionPolicy.evaluate`): any matching `deny` wins at EVERY
/// mode, even YOLO (the deny-floor). Otherwise the most specific matching
/// `allow` / `ask` applies, but only in Guarded (allow-rules are suspended in
/// Panic, moot in YOLO). Reads run unless a deny matches.
public struct PolicyRule: Codable, Sendable, Identifiable, Equatable {
    public enum Decision: String, Codable, Sendable { case allow, deny, ask }
    /// Where the rule came from, `user` (added in the cockpit / CLI) or
    /// `learned` (proposed by the model and applied by a human, A.4).
    public enum Source: String, Codable, Sendable { case user, learned }

    public var id: String
    public var enabled: Bool
    /// Optional account scope (matched against the action's `account` arg).
    /// `nil` / empty = applies to every account.
    public var account: String?
    /// Tool selector: exact (`mail.archive`), prefix (`mail.*`), or `*` (any).
    public var toolPattern: String
    /// Extra arg constraints, key → case-insensitive substring the action's
    /// arg must contain (e.g. `["from": "news.example.com"]`).
    public var match: [String: String]
    public var decision: Decision
    public var source: Source
    public var createdAt: String

    public init(id: String = String(UUID().uuidString.prefix(8)),
                enabled: Bool = true,
                account: String? = nil,
                toolPattern: String,
                match: [String: String] = [:],
                decision: Decision,
                source: Source = .user,
                createdAt: String = Timestamps.now()) {
        self.id = id
        self.enabled = enabled
        self.account = account
        self.toolPattern = toolPattern
        self.match = match
        self.decision = decision
        self.source = source
        self.createdAt = createdAt
    }

    /// How many constraints this rule pins down, the tie-breaker when several
    /// rules match (the most specific allow/deny wins).
    public var specificity: Int {
        var n = match.count
        if let a = account, !a.isEmpty { n += 1 }
        if toolPattern != "*" { n += 1 }
        return n
    }

    /// Does this rule apply to the given action? Tool pattern + optional account
    /// scope + every `match` constraint must hold (AND).
    public func matches(toolID: String, args: [String: String]) -> Bool {
        guard enabled, Self.toolMatches(pattern: toolPattern, toolID: toolID) else { return false }
        if let acc = account, !acc.isEmpty {
            guard (args["account"] ?? "").caseInsensitiveCompare(acc) == .orderedSame else { return false }
        }
        for (k, needle) in match {
            guard let actual = args[k],
                  actual.range(of: needle, options: .caseInsensitive) != nil else { return false }
        }
        return true
    }

    static func toolMatches(pattern: String, toolID: String) -> Bool {
        if pattern == "*" { return true }
        if pattern.hasSuffix(".*") { return toolID.hasPrefix(String(pattern.dropLast(1))) }
        return pattern == toolID
    }
}
