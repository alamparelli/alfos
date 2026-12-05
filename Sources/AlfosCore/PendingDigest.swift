import Foundation
import CryptoKit
import GRDB

/// Integrity check for queued approvals.
///
/// The canonical form of an argument set is: the keys sorted in ascending
/// order, each rendered as `key=value`, joined with a single `\n` (no trailing
/// newline). The UTF-8 bytes of that string are hashed with SHA-256 and the
/// digest is returned as lowercase hex. The encoding is deterministic and does
/// not depend on dictionary iteration order.
public enum PendingDigest {
    public static func digest(of args: [String: String]) -> String {
        let canonical = args.keys.sorted().map { "\($0)=\(args[$0] ?? "")" }.joined(separator: "\n")
        return SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Single source of truth for the one-line summary of a queued call. Used
    /// when enqueueing and when recomputing what the human is shown.
    public static func summary(toolID: String, args: [String: String]) -> String {
        "\(toolID) " + args.map { "\($0)=\($1)" }.sorted().joined(separator: " ")
    }
}

/// First-seen digests of pending approvals, stored in `alfos.sqlite` (outside
/// `~/alfos/pending`, so a process that can rewrite a queue file cannot also
/// rewrite the digest).
///
/// Limit: only the cockpit writes this table, at the first read of a pending
/// entry, and the FIRST observation wins. An entry modified before the cockpit
/// first reads it is not detected. That window is what a future HMAC-based
/// design closes.
public final class PendingDigestDB: @unchecked Sendable {
    private let queue: DatabaseQueue

    init(queue: DatabaseQueue) { self.queue = queue }

    static func registerMigrations(_ m: inout DatabaseMigrator) {
        m.registerMigration("pending_digest_v1") { db in
            try db.execute(sql: """
                CREATE TABLE pending_digest (
                    id         TEXT PRIMARY KEY,
                    tool       TEXT NOT NULL,
                    digest     TEXT NOT NULL,
                    first_seen TEXT NOT NULL
                );
                """)
        }
    }

    /// Records the digest unless one already exists for `id` (first wins).
    public func recordIfAbsent(id: String, tool: String, digest: String) {
        try? queue.write { db in
            try db.execute(sql: """
                INSERT OR IGNORE INTO pending_digest (id, tool, digest, first_seen)
                VALUES (?, ?, ?, ?);
                """, arguments: [id, tool, digest, Timestamps.now()])
        }
    }

    public func digest(for id: String) -> String? {
        try? queue.read { db in
            try String.fetchOne(db, sql: "SELECT digest FROM pending_digest WHERE id = ?;", arguments: [id])
        }
    }

    public func remove(id: String) {
        try? queue.write { db in
            try db.execute(sql: "DELETE FROM pending_digest WHERE id = ?;", arguments: [id])
        }
    }
}
