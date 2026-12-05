import Foundation
import Network

/// Minimal synchronous IMAP-over-TLS client, JUST enough to archive Gmail.
///
/// Gmail can't be archived through Mail.app's AppleScript layer (a scripted
/// move/delete never removes the `\Inbox` label server-side, empirically
/// verified). So for opted-in Gmail accounts the harness archives HERE, directly
/// on the server (the truth source): it `UID MOVE`s the message out of INBOX
/// into All Mail, which is exactly how Gmail archiving drops the `\Inbox` label
/// while keeping the message. No local/server divergence, no Trash detour.
/// (Removing `\Inbox` via `STORE -X-GM-LABELS` is a no-op from within INBOX,
/// see the note in `archiveByMessageID`, so MOVE is the reliable primitive.)
///
/// Scope is deliberately tiny: LOGIN, SELECT INBOX, UID SEARCH by Message-ID,
/// discover the localized All Mail folder via `\All`, `UID MOVE` into it. Not a
/// general IMAP library. App password comes from the Keychain; it is never
/// logged. Blocking by design (semaphores over NWConnection) so it slots into
/// the synchronous harness like OSAScript.
public final class IMAPClient {
    public enum IMAPError: Error, CustomStringConvertible {
        case connect(String)
        case timeout(String)
        case server(String)        // server replied NO/BAD
        public var description: String {
            switch self {
            case .connect(let s): return "imap connect: \(s)"
            case .timeout(let s): return "imap timeout: \(s)"
            case .server(let s):  return "imap server: \(s)"
            }
        }
    }

    private let conn: NWConnection
    private let queue = DispatchQueue(label: "be.obsidian-it.alf.imap")
    private let ioTimeout: TimeInterval
    private var tagSeq = 0
    private var buffer = ""   // accumulated decoded bytes not yet consumed

    public init(host: String, port: UInt16, ioTimeout: TimeInterval = 20) {
        self.ioTimeout = ioTimeout
        let params = NWParameters(tls: NWProtocolTLS.Options())
        self.conn = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? 993,
            using: params)
    }

    // MARK: High-level

    /// Remove `\Inbox` from every INBOX message whose RFC Message-ID is in
    /// `messageIDs` (i.e. archive them, Gmail-style). Returns the count archived.
    public static func archiveByMessageID(
        host: String, port: UInt16, email: String, password: String,
        messageIDs: [String]
    ) throws -> Int {
        let c = IMAPClient(host: host, port: port)
        try c.open()
        defer { c.close() }
        try c.login(email: email, password: password)
        // Archiving = removing the message from INBOX. From within INBOX, Gmail
        // does NOT expose `\Inbox` as an X-GM-LABELS value (the selected folder is
        // implicit), so `STORE -X-GM-LABELS (\Inbox)` is a no-op. The reliable op
        // is to MOVE it out of INBOX into All Mail, which removes `\Inbox` while
        // keeping the message (it already lives in All Mail). All Mail's name is
        // localized ([Gmail]/Tous les messages in FR), so discover it by \All.
        let allMail = try c.findAllMailFolder()
        _ = try c.command("SELECT INBOX")
        var archived = 0
        for mid in messageIDs {
            // Bracket the bare AppleScript `message id` so `HEADER MESSAGE-ID`
            // matches the full `<id>`, not a substring of some longer id.
            let needle = mid.hasPrefix("<") ? mid : "<\(mid)>"
            let uids = try c.uidSearchByMessageID(needle)
            for uid in uids {
                _ = try c.command("UID MOVE \(uid) \(c.quoted(allMail))")
                archived += 1
            }
        }
        _ = try? c.command("LOGOUT")
        return archived
    }

    /// Connectivity + auth check only (used by a "Test connection" action).
    public static func verifyLogin(host: String, port: UInt16, email: String, password: String) throws {
        let c = IMAPClient(host: host, port: port)
        try c.open()
        defer { c.close() }
        try c.login(email: email, password: password)
        _ = try? c.command("LOGOUT")
    }

    // MARK: Connection

    private func open() throws {
        let sem = DispatchSemaphore(value: 0)
        var failure: Error?
        conn.stateUpdateHandler = { state in
            switch state {
            case .ready: sem.signal()
            case .failed(let e), .waiting(let e): failure = e; sem.signal()
            default: break
            }
        }
        conn.start(queue: queue)
        if sem.wait(timeout: .now() + ioTimeout) == .timedOut { throw IMAPError.timeout("connect") }
        if let failure { throw IMAPError.connect("\(failure)") }
        _ = try readUntilGreeting()   // server sends "* OK ..." on connect
    }

    public func close() {
        conn.cancel()
    }

    private func login(email: String, password: String) throws {
        _ = try command("LOGIN \(quoted(email)) \(quoted(password))")
    }

    /// Discover the All Mail folder (special-use `\All`), whose IMAP name is
    /// localized (`[Gmail]/All Mail` EN, `[Gmail]/Tous les messages` FR). Parses
    /// `* LIST (\HasNoChildren \All) "/" "<name>"` and returns the quoted name.
    private func findAllMailFolder() throws -> String {
        let resp = try command("LIST \"\" \"*\"")
        for line in resp.components(separatedBy: "\r\n")
        where line.hasPrefix("* LIST") && line.contains("\\All") {
            // The mailbox name is the final quoted token on the line.
            guard let close = line.range(of: "\"", options: .backwards),
                  let open = line[..<close.lowerBound].range(of: "\"", options: .backwards)
            else { continue }
            return String(line[open.upperBound..<close.lowerBound])
        }
        return "[Gmail]/All Mail"   // fallback (English default)
    }

    /// `* SEARCH 12 34 56` → [12, 34, 56]. Message-ID is matched as a header
    /// substring, which is how Gmail IMAP resolves it.
    private func uidSearchByMessageID(_ messageID: String) throws -> [UInt64] {
        let resp = try command("UID SEARCH HEADER MESSAGE-ID \(quoted(messageID))")
        for line in resp.components(separatedBy: "\r\n") where line.uppercased().hasPrefix("* SEARCH") {
            return line.split(separator: " ").dropFirst(2).compactMap { UInt64($0) }
        }
        return []
    }

    // MARK: Wire

    /// Send a tagged command, read until its tagged completion. Returns the full
    /// response text (untagged lines included). Throws on NO/BAD.
    @discardableResult
    private func command(_ cmd: String) throws -> String {
        tagSeq += 1
        let tag = "a\(tagSeq)"
        try rawSend("\(tag) \(cmd)\r\n")
        let prefix = "\(tag) "
        while true {
            if let line = buffer.components(separatedBy: "\r\n").first(where: { $0.hasPrefix(prefix) }) {
                let status = line.dropFirst(prefix.count).uppercased()
                if status.hasPrefix("OK") { return drainBuffer() }
                throw IMAPError.server(line)
            }
            try fill()
        }
    }

    private func readUntilGreeting() throws -> String {
        while true {
            if buffer.range(of: "\r\n") != nil { return drainBuffer() }
            try fill()
        }
    }

    private func drainBuffer() -> String { defer { buffer = "" }; return buffer }

    private func fill() throws {
        let sem = DispatchSemaphore(value: 0)
        var chunk = Data()
        var failure: Error?
        var ended = false
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, isComplete, e in
            if let data { chunk = data }
            if let e { failure = e }
            ended = isComplete
            sem.signal()
        }
        if sem.wait(timeout: .now() + ioTimeout) == .timedOut { throw IMAPError.timeout("read") }
        if let failure { throw IMAPError.connect("\(failure)") }
        if chunk.isEmpty && ended { throw IMAPError.connect("connection closed") }
        buffer += String(decoding: chunk, as: UTF8.self)
    }

    private func rawSend(_ s: String) throws {
        let sem = DispatchSemaphore(value: 0)
        var failure: Error?
        conn.send(content: Data(s.utf8), completion: .contentProcessed { e in failure = e; sem.signal() })
        if sem.wait(timeout: .now() + ioTimeout) == .timedOut { throw IMAPError.timeout("write") }
        if let failure { throw IMAPError.connect("\(failure)") }
    }

    /// IMAP quoted-string: wrap in double quotes, backslash-escape `\` and `"`.
    private func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\")
                 .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
