import Foundation
import GRDB

/// Read-only window onto Messages' `~/Library/Messages/chat.db`, the inbound
/// side iMessage has no AppleScript for. Used by the `imessage.read` tool.
///
/// Requires Full Disk Access (chat.db is TCC-protected): the cockpit app and the
/// `alfos` launchd helper must each be granted it, else every query throws
/// `notAccessible`. The connection is opened `readonly` so we never write to a
/// store Messages.app owns.
public enum MessagesDB {

    public struct InboundMessage: Equatable, Sendable {
        public let date: String     // local "YYYY-MM-DD HH:MM:SS"
        public let epoch: Double     // unix seconds, for ordering/window logic
        public let handle: String    // sender handle (phone / Apple-ID email)
        public let text: String
    }

    public enum MessagesError: Error, CustomStringConvertible {
        case notAccessible(String)
        public var description: String {
            switch self {
            case .notAccessible(let m): return "chat.db not readable (grant Full Disk Access): \(m)"
            }
        }
    }

    static var chatDBPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Messages/chat.db").path
    }

    /// Apple's Core Data epoch (2001-01-01) → unix epoch offset. `message.date` is
    /// nanoseconds since 2001 on modern macOS.
    private static let appleEpochOffset = 978_307_200.0

    /// Recent INBOUND text messages, newest first. All filters optional.
    /// `from` matches the handle ignoring spaces (chat.db stores `+324…`, config
    /// may carry the same with/without spaces). `contains` is a substring on text.
    public static func recentInbound(from handle: String? = nil, sinceMinutes: Int? = nil,
                                     contains: String? = nil, limit: Int = 20) throws -> [InboundMessage] {
        var config = Configuration()
        config.readonly = true
        let queue: DatabaseQueue
        do {
            queue = try DatabaseQueue(path: chatDBPath, configuration: config)
        } catch {
            throw MessagesError.notAccessible("\(error)")
        }
        return try queue.read { db in
            // text IS NULL on messages whose body lives only in `attributedBody`
            // (rich content); short text replies, what we harvest, populate text.
            var sql = """
                SELECT m.date AS rawdate, h.id AS handle, m.text AS text
                FROM message m JOIN handle h ON m.handle_id = h.ROWID
                WHERE m.is_from_me = 0 AND m.text IS NOT NULL AND m.text != ''
                """
            var args: [DatabaseValueConvertible] = []
            if let handle, !handle.isEmpty {
                sql += " AND replace(h.id, ' ', '') = replace(?, ' ', '')"
                args.append(handle)
            }
            if let sinceMinutes {
                let cutoff = (Date().timeIntervalSince1970 - Double(sinceMinutes) * 60 - appleEpochOffset) * 1e9
                sql += " AND m.date > ?"
                args.append(cutoff)
            }
            if let contains, !contains.isEmpty {
                sql += " AND m.text LIKE ?"
                args.append("%\(contains)%")
            }
            sql += " ORDER BY m.date DESC LIMIT ?"
            args.append(limit)

            return try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args)).map { row in
                let raw = (row["rawdate"] as Int64?) ?? 0
                let epoch = Double(raw) / 1e9 + appleEpochOffset
                return InboundMessage(date: Self.localString(epoch), epoch: epoch,
                                      handle: row["handle"], text: row["text"])
            }
        }
    }

    private static func localString(_ epoch: Double) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: Date(timeIntervalSince1970: epoch))
    }
}
