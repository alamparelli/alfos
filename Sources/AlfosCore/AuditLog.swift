import Foundation

/// The audit row shape, shared by `AuditDB` (writer/reader) and the cockpit /
/// CLI (display).
public struct AuditEntry: Codable, Sendable {
    public let timestamp: String
    public let actor: String
    public let action: String
    public let accountId: String?
    public let details: [String: String]
    public let outcome: String
    public let reason: String?
}

/// Process-wide audit façade. Every surface, the cockpit, the `alfos` CLI, the
/// MCP shim, and `HarnessRunner`, writes and reads the audit trail THROUGH this
/// one object instead of each opening its own `AlfosDB`, so "what Alfos did" has
/// a single, consistent source (and the in-app Audit tab shows everything).
///
/// Backed by the shared `AlfosDB` at `ConfigDir.url` (the same SQLite file all
/// processes already point at; SQLite handles cross-process locking). Opening it
/// is best-effort: a missing/locked journal must never stop an action from
/// running, so every call degrades to a no-op / empty result rather than throwing.
///
/// Note: this re-introduces a singleton that an earlier refactor had replaced
/// with dependency injection, deliberately, to centralize the audit trail.
public final class AuditLog: @unchecked Sendable {
    public static let shared = AuditLog()

    private let db: AlfosDB?
    private init() { self.db = try? AlfosDB() }   // AlfosDB() defaults to ConfigDir.url

    /// Record one action + outcome. Never throws, auditing must not break the
    /// thing being audited.
    public func log(actor: String, action: String, accountId: String? = nil,
                    details: [String: String] = [:], outcome: String, reason: String? = nil) {
        try? db?.audit.append(actor: actor, action: action, accountId: accountId,
                              details: details, outcome: outcome, reason: reason)
    }

    /// Most recent entries (newest first), capped so the UI never loads everything.
    public func recent(limit: Int = 200) -> [AuditEntry] {
        (try? db?.audit.recent(limit: limit)) ?? []
    }

    public func count() -> Int { (try? db?.audit.count()) ?? 0 }

    /// Hash-chain verification of the whole trail. Unlike the other calls this throws
    /// (and returns nil when the journal cannot be opened): a verifier must not
    /// degrade silently to "OK".
    public func verifyChain() throws -> AuditChainReport? { try db?.audit.verifyChain() }

    /// Substring search across the whole audit trail (action / actor / outcome /
    /// reason / account / details). Newest first, capped.
    public func search(_ query: String, limit: Int = 200) -> [AuditEntry] {
        (try? db?.audit.search(query, limit: limit)) ?? []
    }

    /// Actions auto-approved by an allow-rule today, the `dailyMutationCap`
    /// bound (A.2). Degrades to 0 (which never trips the cap) if the DB is absent.
    public func mutationsToday() -> Int { (try? db?.audit.countMutationsToday()) ?? 0 }

    /// Housekeeping: drop entries older than `days`. Returns the number removed.
    @discardableResult
    public func purge(olderThanDays days: Int) -> Int {
        (try? db?.audit.purgeOlderThan(days: days)) ?? 0
    }
}
