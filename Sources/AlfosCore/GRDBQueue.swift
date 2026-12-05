import Foundation
import GRDB

/// Shared GRDB plumbing: opens a `DatabaseQueue` at a given path with the
/// standard configuration (`foreignKeysEnabled`) and runs the supplied
/// migrator. Used by `HeadersCache`, `BodiesCache`, and `RulesDB`, three
/// caches that each used to inline the same four lines of init code.
internal enum GRDBQueue {
    /// Open a database file under the app's config directory, ensuring the
    /// directory exists first. Migrations run synchronously before the
    /// queue is returned, so callers don't have to remember to migrate.
    static func openOnDisk(filename: String, migrator: DatabaseMigrator) throws -> DatabaseQueue {
        try ConfigDir.ensure()
        let url = ConfigDir.url.appendingPathComponent(filename)
        return try open(path: url.path, migrator: migrator)
    }

    /// In-memory variant for tests. Same migration sequence, no disk I/O.
    static func openInMemory(migrator: DatabaseMigrator) throws -> DatabaseQueue {
        try open(path: ":memory:", migrator: migrator)
    }

    /// Lower-level entry point. The disk- and memory-backed factories both
    /// funnel through here so configuration changes (WAL mode, busy timeout,
    /// foreign keys) stay in one place.
    static func open(path: String, migrator: DatabaseMigrator) throws -> DatabaseQueue {
        var config = Configuration()
        config.foreignKeysEnabled = true
        let queue = try DatabaseQueue(path: path, configuration: config)
        try migrator.migrate(queue)
        return queue
    }
}
