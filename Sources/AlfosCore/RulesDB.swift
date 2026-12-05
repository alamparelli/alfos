import Foundation
import GRDB

/// SQLite store for `PolicyRule`s, in the shared `alfos.sqlite`. Named
/// `policy_rules` (not `rules`) so it never collides with the orphaned pre-pivot
/// `rules` table that lingers in older databases. `match` is JSON-encoded so the
/// constraint set stays free-form.
public final class RulesDB: @unchecked Sendable {
    private let queue: DatabaseQueue
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(queue: DatabaseQueue) { self.queue = queue }

    public static func registerMigrations(_ m: inout DatabaseMigrator) {
        m.registerMigration("policy_rules_v1") { db in
            try db.execute(sql: """
                CREATE TABLE policy_rules (
                    id           TEXT PRIMARY KEY,
                    enabled      INTEGER NOT NULL,
                    account      TEXT,
                    tool_pattern TEXT NOT NULL,
                    match_json   TEXT NOT NULL,
                    decision     TEXT NOT NULL,
                    source       TEXT NOT NULL,
                    created_at   TEXT NOT NULL
                );
                """)
            try db.execute(sql: "CREATE INDEX idx_rules_enabled ON policy_rules(enabled);")
        }
    }

    // MARK: - Reads

    /// Every rule, newest first.
    public func all() throws -> [PolicyRule] {
        try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM policy_rules ORDER BY created_at DESC;")
                .compactMap { try? self.decode($0) }
        }
    }

    // MARK: - Writes

    public func upsert(_ r: PolicyRule) throws {
        let matchJSON = (try? String(data: encoder.encode(r.match), encoding: .utf8)) ?? "{}"
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO policy_rules (id, enabled, account, tool_pattern, match_json, decision, source, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    enabled = excluded.enabled, account = excluded.account,
                    tool_pattern = excluded.tool_pattern, match_json = excluded.match_json,
                    decision = excluded.decision, source = excluded.source;
                """, arguments: [r.id, r.enabled, r.account, r.toolPattern,
                                 matchJSON, r.decision.rawValue, r.source.rawValue, r.createdAt])
        }
    }

    public func remove(id: String) throws {
        _ = try queue.write { db in try db.execute(sql: "DELETE FROM policy_rules WHERE id = ?;", arguments: [id]) }
    }

    public func setEnabled(id: String, _ on: Bool) throws {
        try queue.write { db in
            try db.execute(sql: "UPDATE policy_rules SET enabled = ? WHERE id = ?;", arguments: [on, id])
        }
    }

    public func get(id: String) throws -> PolicyRule? {
        try queue.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM policy_rules WHERE id = ?;", arguments: [id])
                .flatMap { try? self.decode($0) }
        }
    }

    // MARK: - Internals

    private func decode(_ row: Row) throws -> PolicyRule {
        let matchJSON: String = row["match_json"]
        let match = (matchJSON.data(using: .utf8).flatMap { try? decoder.decode([String: String].self, from: $0) }) ?? [:]
        return PolicyRule(
            id: row["id"],
            enabled: (row["enabled"] as Int) != 0,
            account: row["account"],
            toolPattern: row["tool_pattern"],
            match: match,
            decision: PolicyRule.Decision(rawValue: row["decision"]) ?? .ask,
            source: PolicyRule.Source(rawValue: row["source"]) ?? .user,
            createdAt: row["created_at"])
    }
}

/// Process-wide rules façade, mirrors `AuditLog`: every surface reads the same
/// rule set through this one object instead of opening its own `AlfosDB`. Writes
/// are best-effort (a locked journal must never break an action), reads degrade
/// to an empty set so the slider default still applies.
public final class RuleStore: @unchecked Sendable {
    public static let shared = RuleStore()
    private let db: AlfosDB?
    private init() { self.db = try? AlfosDB() }

    public func all() -> [PolicyRule] { (try? db?.rules.all()) ?? [] }
    public func get(id: String) -> PolicyRule? { (try? db?.rules.get(id: id)) ?? nil }
    public func upsert(_ r: PolicyRule) { try? db?.rules.upsert(r) }
    public func remove(id: String) { try? db?.rules.remove(id: id) }
    public func setEnabled(id: String, _ on: Bool) { try? db?.rules.setEnabled(id: id, on) }
}
