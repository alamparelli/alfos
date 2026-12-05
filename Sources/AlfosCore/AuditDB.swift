import Foundation
import CryptoKit
import GRDB

/// Result of `AuditDB.verifyChain()`.
public struct AuditChainReport: Equatable, Sendable {
    /// Hashed rows whose hash and link to the previous row checked out.
    public let verified: Int
    /// Rows written before the chain existed (NULL hash, before the first hashed row).
    public let legacy: Int
    /// Row id of the first row that fails verification, `nil` when the chain is intact.
    public let firstBreakRowID: Int64?
    public var isIntact: Bool { firstBreakRowID == nil }
}

/// SQLite-backed replacement for `audit.jsonl`. Same `AuditEntry` shape as
/// the JSONL log, indexed for the two hot queries:
/// - `countSentToday()`, daily send cap
/// - `countMutationsToday()`, SEC-025 daily mutation cap
/// Both used to re-parse the entire JSONL file on every call; the new
/// indexes make them O(log n).
///
/// `details` stays JSON-encoded so we can keep the entry shape free-form
/// (the JSONL never had a fixed schema for it). The schema reserves
/// `reason` as a first-class column because the mutation-cap query
/// filters on it (`reason = 'rule_llm_trust'`).
public final class AuditDB: @unchecked Sendable {
    private let queue: DatabaseQueue
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(queue: DatabaseQueue) {
        self.queue = queue
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        self.encoder = enc
        self.decoder = JSONDecoder()
    }

    public static func registerMigrations(_ m: inout DatabaseMigrator) {
        m.registerMigration("audit_v1") { db in
            try db.execute(sql: """
                CREATE TABLE audit (
                    id          INTEGER PRIMARY KEY AUTOINCREMENT,
                    timestamp   TEXT NOT NULL,
                    actor       TEXT NOT NULL,
                    action      TEXT NOT NULL,
                    account_id  TEXT,
                    outcome     TEXT NOT NULL,
                    reason      TEXT,
                    details     TEXT NOT NULL
                );
                """)
            try db.execute(sql: "CREATE INDEX idx_audit_time ON audit(timestamp);")
            try db.execute(sql: """
                CREATE INDEX idx_audit_action_outcome_time
                    ON audit(action, outcome, timestamp);
                """)
        }
        // Tamper evidence: each row stores the hash of the previous row and its own
        // hash (see `chainHash`). Nullable so rows written before this migration stay
        // valid and are reported as "legacy".
        m.registerMigration("audit_hash_chain") { db in
            try db.execute(sql: "ALTER TABLE audit ADD COLUMN prev_hash TEXT;")
            try db.execute(sql: "ALTER TABLE audit ADD COLUMN hash TEXT;")
        }
    }

    // MARK: - Writes

    public func append(
        actor: String = "mcp",
        action: String,
        accountId: String?,
        details: [String: String] = [:],
        outcome: String,
        reason: String? = nil,
        timestamp: String? = nil
    ) throws {
        let ts = timestamp ?? Timestamps.now()
        let detailsJSON: String
        do {
            let data = try encoder.encode(details)
            detailsJSON = String(data: data, encoding: .utf8) ?? "{}"
        } catch {
            detailsJSON = "{}"
        }
        // Details as hashed: the decoded form of what is stored, so verification
        // (which reads the JSON back) recomputes the same canonical string.
        let hashedDetails = details
        try queue.write { db in
            // Link to the latest row in the SAME write transaction, so concurrent
            // appends cannot fork the chain. A NULL hash (legacy row) or an empty
            // table both link to "".
            let prev = try String.fetchOne(db, sql: "SELECT hash FROM audit ORDER BY id DESC LIMIT 1;") ?? ""
            let hash = Self.chainHash(prevHash: prev, timestamp: ts, actor: actor, action: action,
                                      accountId: accountId, outcome: outcome, reason: reason,
                                      details: hashedDetails)
            try db.execute(sql: """
                INSERT INTO audit (timestamp, actor, action, account_id, outcome, reason, details, prev_hash, hash)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
                """, arguments: [ts, actor, action, accountId, outcome, reason, detailsJSON, prev, hash])
        }
    }

    // MARK: - Hash chain

    /// Canonical details: keys sorted ascending, each rendered `key=value`, joined by
    /// a single `\n` (no trailing newline). Same form as `PendingDigest`.
    static func canonicalDetails(_ details: [String: String]) -> String {
        details.keys.sorted().map { "\($0)=\(details[$0] ?? "")" }.joined(separator: "\n")
    }

    /// Canonical payload of one audit row, fields joined by `\n`:
    /// `prev_hash, timestamp, actor, action, account_id ("" if nil), outcome,
    /// reason ("" if nil), canonicalDetails`.
    static func chainPayload(prevHash: String, timestamp: String, actor: String, action: String,
                             accountId: String?, outcome: String, reason: String?,
                             details: [String: String]) -> String {
        [prevHash, timestamp, actor, action, accountId ?? "", outcome, reason ?? "",
         canonicalDetails(details)].joined(separator: "\n")
    }

    /// SHA-256 (lowercase hex) of `chainPayload`.
    static func chainHash(prevHash: String, timestamp: String, actor: String, action: String,
                          accountId: String?, outcome: String, reason: String?,
                          details: [String: String]) -> String {
        let payload = chainPayload(prevHash: prevHash, timestamp: timestamp, actor: actor,
                                   action: action, accountId: accountId, outcome: outcome,
                                   reason: reason, details: details)
        return SHA256.hash(data: Data(payload.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Walks the log in id order and checks the hash chain.
    /// - NULL-hash rows before the first hashed row are `legacy` and skipped.
    /// - From the first hashed row on, each row must (a) have a non-NULL hash,
    ///   (b) have `prev_hash` equal to the previous row's stored hash, and (c) have a
    ///   stored hash equal to the hash recomputed from its own fields. The first row
    ///   failing any of these is the break (`firstBreakRowID`). So editing a row's
    ///   fields breaks AT that row; deleting a middle row breaks at the row after it.
    /// - The first hashed row's own `prev_hash` is trusted as the anchor (it is "" on
    ///   a fresh chain, or points at a row removed by `purgeOlderThanDays`). Dropping
    ///   the newest rows (truncation) is not detectable by a plain hash chain.
    public func verifyChain() throws -> AuditChainReport {
        try queue.read { db in
            var verified = 0, legacy = 0
            var previousHash: String?          // nil until the first hashed row is seen
            let rows = try Row.fetchCursor(db, sql: "SELECT * FROM audit ORDER BY id ASC;")
            while let row = try rows.next() {
                let id: Int64 = row["id"]
                let stored: String? = row["hash"]
                guard let stored else {
                    if previousHash == nil { legacy += 1; continue }
                    return AuditChainReport(verified: verified, legacy: legacy, firstBreakRowID: id)
                }
                let prev: String = row["prev_hash"] ?? ""
                if let previousHash, prev != previousHash {
                    return AuditChainReport(verified: verified, legacy: legacy, firstBreakRowID: id)
                }
                let entry = try self.decode(row)
                let recomputed = Self.chainHash(prevHash: prev, timestamp: entry.timestamp,
                                                actor: entry.actor, action: entry.action,
                                                accountId: entry.accountId, outcome: entry.outcome,
                                                reason: entry.reason, details: entry.details)
                if recomputed != stored {
                    return AuditChainReport(verified: verified, legacy: legacy, firstBreakRowID: id)
                }
                previousHash = stored
                verified += 1
            }
            return AuditChainReport(verified: verified, legacy: legacy, firstBreakRowID: nil)
        }
    }

    // MARK: - Reads

    /// Count `send`-action / `sent`-outcome rows since `00:00 UTC today`.
    /// O(log n) via `idx_audit_action_outcome_time`.
    public func countSentToday() throws -> Int {
        let dayStart = String(Timestamps.now().prefix(10)) + "T00:00:00Z"
        return try queue.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM audit
                WHERE action = 'send' AND outcome = 'sent' AND timestamp >= ?;
                """, arguments: [dayStart]) ?? 0
        }
    }

    /// Counts actions auto-approved by an **allow-rule** since `00:00 UTC today`
    /// Capped by the `HarnessConfig.dailyMutationCap` bound (A.2). Matches the audit
    /// contract `HarnessRunner` writes for a rule-driven auto-run:
    /// `outcome = 'executed'`, `reason LIKE 'rule_allow:%'`. (Slider-default
    /// autos and reads are deliberately NOT counted, only rule trust is capped.)
    public func countMutationsToday() throws -> Int {
        let dayStart = String(Timestamps.now().prefix(10)) + "T00:00:00Z"
        return try queue.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM audit
                WHERE outcome = 'executed'
                  AND reason LIKE 'rule_allow:%'
                  AND timestamp >= ?;
                """, arguments: [dayStart]) ?? 0
        }
    }

    /// Read a window of recent entries, for the in-app audit viewer.
    /// Most recent first. `limit` caps the response so a giant audit log
    /// doesn't load 100k rows into the UI.
    public func recent(limit: Int = 200) throws -> [AuditEntry] {
        try queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT * FROM audit ORDER BY id DESC LIMIT ?;
                """, arguments: [limit])
            return try rows.map { try self.decode($0) }
        }
    }

    public func count() throws -> Int {
        try queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM audit") ?? 0
        }
    }

    /// Full-text-ish search for the in-app audit viewer: matches the query
    /// (case-insensitive, substring) against action, actor, outcome, reason,
    /// account and the raw details JSON. Spans the WHOLE log, not just the recent
    /// window. Most recent first, capped by `limit`.
    public func search(_ query: String, limit: Int = 200) throws -> [AuditEntry] {
        let q = "%\(query)%"
        return try queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT * FROM audit
                WHERE action LIKE ? OR actor LIKE ? OR outcome LIKE ?
                   OR IFNULL(reason,'') LIKE ? OR IFNULL(account_id,'') LIKE ?
                   OR details LIKE ?
                ORDER BY id DESC LIMIT ?;
                """, arguments: [q, q, q, q, q, q, limit])
            return try rows.map { try self.decode($0) }
        }
    }

    /// Drops rows older than `keepDays` days. Optional housekeeping.
    /// the audit log is small per-row but accumulates over years.
    @discardableResult
    public func purgeOlderThan(days keepDays: Int) throws -> Int {
        let cutoff = Timestamps.iso8601(Date().addingTimeInterval(-Double(keepDays) * 86_400))
        return try queue.write { db in
            try db.execute(sql: "DELETE FROM audit WHERE timestamp < ?", arguments: [cutoff])
            return db.changesCount
        }
    }

    // MARK: - Internals

    private func decode(_ row: Row) throws -> AuditEntry {
        let detailsJSON: String = row["details"]
        var details: [String: String] = [:]
        if let data = detailsJSON.data(using: .utf8),
           let decoded = try? decoder.decode([String: String].self, from: data) {
            details = decoded
        }
        return AuditEntry(
            timestamp: row["timestamp"],
            actor: row["actor"],
            action: row["action"],
            accountId: row["account_id"],
            details: details,
            outcome: row["outcome"],
            reason: row["reason"]
        )
    }
}
