import Foundation
import GRDB

/// Top-level database façade. After the OSAScript pivot (Phase 3 rip) the only
/// schemas that survive in `alfos.sqlite` are the small, frequently-read ones
/// the harness needs: `audit`, `policy_rules`, and `feedback`. The mail / memory /
/// accounts / profiles / labels / outbox / trust schemas, and the separate
/// `memory.sqlite`, were removed with the code that used them.
///
/// Callers create one instance and inject it (CLI `alfos`, the cockpit).
public final class AlfosDB: @unchecked Sendable {
    public let audit: AuditDB
    public let rules: RulesDB
    public let feedback: FeedbackDB
    public let pendingDigests: PendingDigestDB

    /// Opens `alfos.sqlite` at its default on-disk location (under
    /// `~/Library/Application Support/alfos/`). Migrations run synchronously.
    public convenience init() throws {
        self.init(queue: try GRDBQueue.openOnDisk(filename: "alfos.sqlite", migrator: Self.migrator))
    }

    /// Open `alfos.sqlite` inside an arbitrary directory, used by the `alfos`
    /// CLI to share the cockpit's data dir. Creates the directory if missing.
    public convenience init(configDir: URL) throws {
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let url = configDir.appendingPathComponent("alfos.sqlite")
        self.init(queue: try GRDBQueue.open(path: url.path, migrator: Self.migrator))
    }

    /// In-memory variant for tests.
    public static func inMemory() throws -> AlfosDB {
        AlfosDB(queue: try GRDBQueue.openInMemory(migrator: Self.migrator))
    }

    private init(queue: DatabaseQueue) {
        self.audit = AuditDB(queue: queue)
        self.rules = RulesDB(queue: queue)
        self.feedback = FeedbackDB(queue: queue)
        self.pendingDigests = PendingDigestDB(queue: queue)
    }

    /// Migrator for `alfos.sqlite`. Existing databases keep their now-orphaned
    /// pre-pivot tables (GRDB tolerates applied-but-unregistered migrations);
    /// fresh databases get `audit` + `policy_rules` + `feedback`. The new rules
    /// table is `policy_rules`, distinct from the orphaned `rules`.
    private static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        AuditDB.registerMigrations(&m)
        RulesDB.registerMigrations(&m)
        FeedbackDB.registerMigrations(&m)
        PendingDigestDB.registerMigrations(&m)
        return m
    }
}
