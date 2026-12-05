import Foundation

/// A transport for the ask/answer loop: it knows how to PUSH a question to the
/// owner and (for async channels) how to HARVEST the reply back. Everything past
/// `harvest` is channel-agnostic, the answer lands in `FeedbackStore` normalized,
/// and the injection seam never learns which medium carried it.
///
/// This is the same shape as `AgentClient` (the looper's CLI catalog): add a
/// channel = append one struct to `AskChannels.all`; the `ask` tool's `channel=`
/// arg and the Settings default both key off `id`, no other change.
public protocol AskChannel: Sendable {
    /// Stored verbatim in `FeedbackItem.channel` (`mail` | `message` | `cockpit`).
    var id: String { get }
    var displayName: String { get }
    /// `true` → answers arrive ASYNC and must be polled (`harvest`). `false` →
    /// the answer is written directly (the cockpit UI calls `AskService.answer`).
    var needsHarvest: Bool { get }
    /// Push `q` to the owner, embedding the `[alfos#id]` correlation tag. Returns
    /// an optional channel handle (e.g. a Message-ID) to store for later matching.
    func deliver(_ q: FeedbackItem) throws -> String?
    /// Scan inbound traffic for answers to `open` questions; return `(id, answer)`
    /// for each matched reply, answer text already normalized (no quote/sig).
    func harvest(open: [FeedbackItem]) -> [(id: String, answer: String)]
    /// Tidy up after a question's answer was captured (e.g. clear the `[alfos#…]`
    /// control mails so they don't pile up). Called once per harvested answer.
    func cleanup(_ q: FeedbackItem)
}

public extension AskChannel {
    func harvest(open: [FeedbackItem]) -> [(id: String, answer: String)] { [] }
    func cleanup(_ q: FeedbackItem) {}
    /// The subject/body tag that correlates a reply to its question.
    func tag(_ q: FeedbackItem) -> String { "[alfos#\(q.id)]" }
}

/// The factory the operator's (or the LLM's) choice flows through. `make(_:)`
/// resolves a per-call `channel=` arg, falling back to the default; unknown ids
/// fall back too, so a hand-edited loop never crashes the ask.
public enum AskChannels {
    public static let defaultId = "mail"

    // iMessage feedback round-trips are unreliable on modern macOS (chat.db): the
    // owner's reply lands as `is_from_me = 1` so an inbound-only filter misses it,
    // and recent bodies live in `attributedBody`, not the `text` column. So the only
    // async channel is mail; `channel=message` falls back to mail via make().
    public static let all: [AskChannel] = [MailAskChannel(), CockpitAskChannel()]

    /// Channel ids in display order, drives the `ask` tool help + a future picker.
    public static var ids: [String] { all.map(\.id) }

    public static func make(_ id: String?) -> AskChannel {
        if let id, let c = all.first(where: { $0.id == id }) { return c }
        return all.first { $0.id == defaultId } ?? all[0]
    }
}

// MARK: - Mail (the natural channel: Alfos already syncs the inbox)

/// Asks via `mail.notify` (owner-only by construction) and harvests the reply
/// out of the owner's INBOX by the subject tag. The reply From is pinned to the
/// owner address, the answer mutates agent behaviour, so an attacker must not be
/// able to inject one by mailing you a `[alfos#id]` subject.
public struct MailAskChannel: AskChannel {
    public init() {}
    public var id: String { "mail" }
    public var displayName: String { "Mail (reply)" }
    public var needsHarvest: Bool { true }

    public func deliver(_ q: FeedbackItem) throws -> String? {
        let firstLine = q.text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? q.text
        let subject = "\(tag(q)) \(firstLine.prefix(120))"
        let body = "\(q.text)\n\n- Reply to this mail to answer (keep \(tag(q)) in the subject)."
        let r = HarnessRunner.executeBuilt(Tools.mailNotify, args: ["subject": subject, "body": body])
        guard r.ok else { throw ToolError.badArg("mail.notify failed: \(r.error)") }
        return nil   // correlation rides the subject tag; no Message-ID needed yet
    }

    public func harvest(open: [FeedbackItem]) -> [(id: String, answer: String)] {
        let owner = HarnessConfig.load().notifyEmail   // owner-only: replies must be FROM the owner
        var out: [(id: String, answer: String)] = []
        for q in open {
            let t = tag(q)
            // 1) Find a REPLY (subject has "Re:"), not just the original self-mail
            //    copy of the question, mail.notify self-mails land in INBOX too,
            //    so reading a body blindly would echo the question back. The hit's
            //    first column gives the account name (not in config), which we then
            //    feed to mail.body (account is required there).
            let search = HarnessRunner.executeBuilt(Tools.mailSearch,
                args: ["account": "all", "mailbox": "all", "subjectContains": t, "from": owner, "limit": "10"])
            guard search.ok, let reply = replyHit(search.output) else { continue }
            // 2) Read the newest matching body from the owner in that account = the reply.
            let body = HarnessRunner.executeBuilt(Tools.mailBody,
                args: ["account": reply.account, "mailbox": reply.mailbox,
                       "subjectContains": t, "from": owner])
            let clean = body.output.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            guard body.ok, !clean.isEmpty else { continue }
            out.append((q.id, clean))
        }
        return out
    }

    /// Once the reply is captured, declutter the `[alfos#id]` thread per the
    /// configured policy (archive out of INBOX | delete | off). Scoped to the
    /// unique tag + `from=owner`, so it can only touch Alfos's own control mails.
    /// Which is why it runs via `executeBuilt` (bypassing the approval gate) like
    /// `deliver` does. Archive is reversible (Gmail: \Inbox dropped over IMAP, the
    /// mail stays in All Mail); delete moves to Trash.
    public func cleanup(_ q: FeedbackItem) {
        let cfg = HarnessConfig.load()
        let mode = cfg.askCleanup.lowercased()
        guard mode != "off" else { return }
        let owner = cfg.notifyEmail
        let t = tag(q)
        // Which account(s) still hold an INBOX copy of the tagged thread?
        let search = HarnessRunner.executeBuilt(Tools.mailSearch,
            args: ["account": "all", "mailbox": "INBOX", "subjectContains": t, "from": owner, "limit": "20"])
        guard search.ok else { return }
        let tool = (mode == "delete") ? Tools.mailDelete : Tools.mailArchive
        for account in inboxAccounts(search.output) {
            _ = HarnessRunner.executeBuilt(tool,
                args: ["account": account, "mailbox": "INBOX", "subjectContains": t, "from": owner])
        }
    }

    /// Distinct account names from `mail.search` hits (column 1 = `acct/box`,
    /// split on the first "/"). De-duped, order-preserving.
    func inboxAccounts(_ searchOutput: String) -> [String] {
        var seen: [String] = []
        for line in searchOutput.split(separator: "\n") {
            guard let col0 = line.components(separatedBy: " || ").first else { continue }
            let account = String(col0.split(separator: "/", maxSplits: 1).first ?? "")
            if !account.isEmpty, !seen.contains(account) { seen.append(account) }
        }
        return seen
    }

    /// `mail.search` prints one line per hit: `acct/box || date || size || from ||
    /// subject`. A reply's subject carries "Re:" (any case); the original does not.
    /// Returns the first reply's (account, mailbox), splitting column 1 on the
    /// first "/" (mailbox names may themselves contain "/", e.g. "[Gmail]/...").
    /// `internal` (not private) so the parsing, the riskiest unverified-live bit,
    /// is unit-tested against synthetic search output.
    func replyHit(_ searchOutput: String) -> (account: String, mailbox: String)? {
        for line in searchOutput.split(separator: "\n") {
            let cols = line.components(separatedBy: " || ")
            guard cols.count >= 5, let subject = cols.last, subject.lowercased().contains("re:") else { continue }
            let loc = cols[0].split(separator: "/", maxSplits: 1).map(String.init)
            let account = loc.first ?? ""
            let mailbox = loc.count > 1 ? loc[1] : "INBOX"
            if !account.isEmpty { return (account, mailbox) }
        }
        return nil
    }
}

// MARK: - Cockpit (the approval popup)

/// The question IS its own delivery: the menu-bar cockpit reads open
/// `channel == "cockpit"` questions and shows an answer card. The human's answer
/// is written straight to the store by
/// the UI (`AskService.answer`), so there is nothing to harvest. This is also the
/// channel an *approval* uses, an approval is a cockpit question with a fixed
/// yes/no vocabulary and a `PendingAction` payload.
public struct CockpitAskChannel: AskChannel {
    public init() {}
    public var id: String { "cockpit" }
    public var displayName: String { "Cockpit" }
    public var needsHarvest: Bool { false }

    public func deliver(_ q: FeedbackItem) throws -> String? { nil }   // the row is the delivery
}
