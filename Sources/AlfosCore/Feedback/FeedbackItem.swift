import Foundation
import GRDB

/// One row of the OPERATOR FEEDBACK feed, the "boucle descendante" (human →
/// loop automations). This is the single normalized sink the injection seam in
/// `LooperRunner` reads, regardless of how the feedback arrived. The transport
/// channel (mail / message / cockpit) dies at `AskChannel.harvest` → `answer`;
/// nothing downstream of this store knows or cares which medium was used.
///
/// Three producers converge here (POLICY.md: Alfos captures + exposes, the LLM
/// interprets):
///   • `.directive`, free-form standing guidance the HUMAN authors
///     ("stop replying to recruiters"). Re-injected every run until it
///     expires; not consumed.
///   • `.verdict`: auto-captured from a cockpit click (a `reject` is signal
///     today thrown to the audit log only).
///   • `.question`: an automation ASKS the human (`ask` tool); the answer is
///     harvested back through whatever channel and injected ONCE into the next
///     run of the loop that asked.
public struct FeedbackItem: Codable, Sendable, Identifiable, Equatable {
    public enum Kind: String, Codable, Sendable { case directive, verdict, question }

    public var id: String
    public var kind: Kind
    /// Directive/verdict prose, or the question text.
    public var text: String
    /// Target loop. `nil` = broadcast to every loop (directives/verdicts).
    /// A `.question` is always tagged to the automation that asked it.
    public var automation: String?
    /// Questions only: the transport id (`mail` | `message` | `cockpit`).
    public var channel: String?
    /// Questions only: channel-specific correlation handle (e.g. a sent
    /// Message-ID) when the subject tag alone isn't enough. Optional.
    public var handle: String?
    /// Questions only: the normalized answer text, once harvested / entered.
    public var answer: String?
    public var createdAt: String
    public var answeredAt: String?
    /// Questions only: stamped when the answer has been handed to a loop run,
    /// so it drops out of the injected block (deliver-once). Directives repeat.
    public var injectedAt: String?
    /// TTL. Past this, the item stops being injected (a stale "oui" must not
    /// drive a loop weeks later); the asking automation applies its default.
    public var expiresAt: String?
    /// Where it came from: `cockpit` | `conversation` | `automation`.
    public var source: String

    public init(id: String = String(UUID().uuidString.prefix(8)),
                kind: Kind, text: String, automation: String? = nil,
                channel: String? = nil, handle: String? = nil, answer: String? = nil,
                createdAt: String = Timestamps.now(), answeredAt: String? = nil,
                injectedAt: String? = nil, expiresAt: String? = nil,
                source: String = "automation") {
        self.id = id; self.kind = kind; self.text = text; self.automation = automation
        self.channel = channel; self.handle = handle; self.answer = answer
        self.createdAt = createdAt; self.answeredAt = answeredAt
        self.injectedAt = injectedAt; self.expiresAt = expiresAt; self.source = source
    }

    /// A question still waiting for the human.
    public var isOpen: Bool { kind == .question && answer == nil }

    /// One line for the injected operator block (French, the loop prompt is FR).
    public var injectionLine: String {
        switch kind {
        case .directive: return "• [directive] \(text)"
        case .verdict:   return "• [verdict] \(text)"
        case .question:
            let a = answer ?? "(no answer)"
            return "• [answer] #\(id) \"\(text.replacingOccurrences(of: "\n", with: " ").prefix(80))\" → \(a)"
        }
    }
}

/// SQLite store for the feedback feed, in the shared `alfos.sqlite`: a plain
/// table the harness reads back.
public final class FeedbackDB: @unchecked Sendable {
    private let queue: DatabaseQueue
    init(queue: DatabaseQueue) { self.queue = queue }

    public static func registerMigrations(_ m: inout DatabaseMigrator) {
        m.registerMigration("feedback_v1") { db in
            try db.execute(sql: """
                CREATE TABLE feedback (
                    id          TEXT PRIMARY KEY,
                    kind        TEXT NOT NULL,
                    text        TEXT NOT NULL,
                    automation  TEXT,
                    channel     TEXT,
                    handle      TEXT,
                    answer      TEXT,
                    created_at  TEXT NOT NULL,
                    answered_at TEXT,
                    injected_at TEXT,
                    expires_at  TEXT,
                    source      TEXT NOT NULL
                );
                """)
        }
        // v2 added a `pending_id` column for a remote-approval feature that was
        // since removed (cockpit approvals stay cockpit-only). The migration is
        // kept so 0.3.5 databases and fresh ones share one schema; the column is
        // unused (never read/written).
        m.registerMigration("feedback_v2_pending") { db in
            try db.execute(sql: "ALTER TABLE feedback ADD COLUMN pending_id TEXT;")
        }
    }

    public func add(_ item: FeedbackItem) throws {
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO feedback
                    (id, kind, text, automation, channel, handle, answer,
                     created_at, answered_at, injected_at, expires_at, source)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO NOTHING;
                """, arguments: [item.id, item.kind.rawValue, item.text, item.automation,
                                 item.channel, item.handle, item.answer, item.createdAt,
                                 item.answeredAt, item.injectedAt, item.expiresAt, item.source])
        }
    }

    /// Open questions on `channel` (awaiting an answer, not expired), the
    /// harvest worklist for that transport.
    public func openQuestions(channel: String) throws -> [FeedbackItem] {
        let now = Timestamps.now()
        return try queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM feedback
                WHERE kind = 'question' AND answer IS NULL AND channel = ?
                  AND (expires_at IS NULL OR expires_at > ?)
                ORDER BY created_at ASC;
                """, arguments: [channel, now]).map(Self.decode)
        }
    }

    /// Record an answer (idempotent, first writer wins, re-harvest is a no-op).
    @discardableResult
    public func answer(id: String, _ text: String) throws -> Bool {
        try queue.write { db in
            try db.execute(sql: """
                UPDATE feedback SET answer = ?, answered_at = ?
                WHERE id = ? AND answer IS NULL;
                """, arguments: [text, Timestamps.now(), id])
            return db.changesCount > 0
        }
    }

    /// What the next run of `automation` should see: standing directives/verdicts
    /// (broadcast or targeted, repeated until expiry) + this loop's freshly
    /// answered questions (delivered once).
    public func pendingInjection(automation: String) throws -> [FeedbackItem] {
        let now = Timestamps.now()
        return try queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM feedback
                WHERE (expires_at IS NULL OR expires_at > ?)
                  AND (
                        (kind IN ('directive','verdict') AND (automation IS NULL OR automation = ?))
                     OR (kind = 'question' AND answer IS NOT NULL AND injected_at IS NULL AND automation = ?)
                      )
                ORDER BY created_at ASC;
                """, arguments: [now, automation, automation]).map(Self.decode)
        }
    }

    /// Stamp answered questions as delivered so they're injected only once.
    public func markInjected(ids: [String]) throws {
        guard !ids.isEmpty else { return }
        let now = Timestamps.now()
        try queue.write { db in
            let qs = databaseQuestionMarks(count: ids.count)
            try db.execute(sql: "UPDATE feedback SET injected_at = ? WHERE id IN (\(qs)) AND injected_at IS NULL;",
                           arguments: StatementArguments([now] + ids))
        }
    }

    public func remove(id: String) throws {
        try queue.write { db in try db.execute(sql: "DELETE FROM feedback WHERE id = ?;", arguments: [id]) }
    }

    /// Housekeeping: drop expired items, and answered+delivered questions older
    /// than `retainDays` (they've done their job). Directives/verdicts are kept
    /// until their own TTL. Run from the harvester so the table self-prunes.
    @discardableResult
    public func gc(retainDays: Int = 30) throws -> Int {
        let now = Timestamps.now()
        let cutoff = Timestamps.iso8601(Date().addingTimeInterval(-Double(retainDays) * 86400))
        return try queue.write { db in
            try db.execute(sql: """
                DELETE FROM feedback
                WHERE (expires_at IS NOT NULL AND expires_at <= ?)
                   OR (kind = 'question' AND injected_at IS NOT NULL AND created_at < ?);
                """, arguments: [now, cutoff])
            return db.changesCount
        }
    }

    /// Recently answered / active items for inspection (`ask.answers`).
    public func recent(automation: String?, limit: Int = 20) throws -> [FeedbackItem] {
        let now = Timestamps.now()
        return try queue.read { db in
            if let automation {
                return try Row.fetchAll(db, sql: """
                    SELECT * FROM feedback
                    WHERE (expires_at IS NULL OR expires_at > ?) AND (automation IS NULL OR automation = ?)
                    ORDER BY created_at DESC LIMIT ?;
                    """, arguments: [now, automation, limit]).map(Self.decode)
            }
            return try Row.fetchAll(db, sql: """
                SELECT * FROM feedback WHERE (expires_at IS NULL OR expires_at > ?)
                ORDER BY created_at DESC LIMIT ?;
                """, arguments: [now, limit]).map(Self.decode)
        }
    }

    private static func decode(_ row: Row) -> FeedbackItem {
        FeedbackItem(id: row["id"],
                     kind: FeedbackItem.Kind(rawValue: row["kind"]) ?? .directive,
                     text: row["text"], automation: row["automation"],
                     channel: row["channel"], handle: row["handle"], answer: row["answer"],
                     createdAt: row["created_at"], answeredAt: row["answered_at"],
                     injectedAt: row["injected_at"], expiresAt: row["expires_at"],
                     source: row["source"])
    }
}

/// Process-wide façade. Opens the same shared `alfos.sqlite` the CLI and cockpit use.
public final class FeedbackStore: @unchecked Sendable {
    public static let shared = FeedbackStore()
    private let db: AlfosDB?
    private init() { self.db = try? AlfosDB() }

    public func add(_ item: FeedbackItem) { try? db?.feedback.add(item) }
    public func openQuestions(channel: String) -> [FeedbackItem] {
        (try? db?.feedback.openQuestions(channel: channel)) ?? []
    }
    @discardableResult
    public func answer(id: String, _ text: String) -> Bool { (try? db?.feedback.answer(id: id, text)) ?? false }
    public func pendingInjection(automation: String) -> [FeedbackItem] {
        (try? db?.feedback.pendingInjection(automation: automation)) ?? []
    }
    public func markInjected(ids: [String]) { try? db?.feedback.markInjected(ids: ids) }
    public func remove(id: String) { try? db?.feedback.remove(id: id) }
    @discardableResult
    public func gc(retainDays: Int = 30) -> Int { (try? db?.feedback.gc(retainDays: retainDays)) ?? 0 }
    public func recent(automation: String?, limit: Int = 20) -> [FeedbackItem] {
        (try? db?.feedback.recent(automation: automation, limit: limit)) ?? []
    }
}
