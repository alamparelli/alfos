import Foundation

/// What kind of effect a tool has on the world, the tag the autonomy slider
/// (`ActionPolicy`) keys off. Replaces the old `destructive: Bool`: one boolean
/// only had two buckets, but the slider needs three. A `read` changes nothing;
/// a `create` writes something reversible / low-stakes (a draft, a reminder, an
/// event); a `destructive` action is irreversible or high-stakes (send, delete,
/// move, archive…).
public enum Effect: String, Codable, Sendable {
    case read, create, destructive
}

/// One tool the harness can run. `build` turns parsed `key=value` args into an
/// AppleScript source + positional argv. `effect` tells the policy whether the
/// call runs immediately or routes through the approval queue. Shared by the CLI
/// and the menu-bar cockpit (the cockpit rebuilds + runs the same tool on approve).
public struct Tool {
    public let id: String
    public let summary: String
    /// What this tool does to the world, the tag the autonomy slider keys off
    /// (see `Effect`). Replaces the old `destructive: Bool`.
    public let effect: Effect
    public let build: ([String: String]) throws -> (script: String, argv: [String])
    /// Native (non-AppleScript) execution. When present, the harness runs this
    /// instead of building + running osascript, e.g. `cal.find` reads iCloud
    /// calendars via EventKit, which AppleScript can't do reliably. A native
    /// tool's `build` only validates args and returns an empty script; executors
    /// MUST check `nativeRun` first. Throwing surfaces as the action's error.
    public let nativeRun: (([String: String]) throws -> String)?
    /// Optional read-only impact preview, computed at queue time and shown on
    /// the approval card BEFORE the human approves (e.g. "594 message(s),
    /// 96.7 MB" for a bulk delete). Returns nil if it can't be computed.
    public let preview: (([String: String]) -> String?)?
    /// Optional cleanup applied to the script's stdout before it's shown/returned
    /// (e.g. `mail.body` strips HTML/quotes/signature out of the raw content).
    public let transform: ((String) -> String)?
    /// For tools that auto-run on a schedule and are frequently no-ops (e.g.
    /// `ask.harvest` polling for replies): given the successful output, return
    /// `false` to SKIP the "executed" audit row so the trail isn't flooded with
    /// "found nothing" ticks. `nil` (default) = always audit. Only consulted on an
    /// auto (non-queued) success; denials, approvals and errors are always logged.
    public let auditAutoRun: ((String) -> Bool)?

    public init(id: String, summary: String, effect: Effect,
                build: @escaping ([String: String]) throws -> (script: String, argv: [String]),
                nativeRun: (([String: String]) throws -> String)? = nil,
                preview: (([String: String]) -> String?)? = nil,
                transform: ((String) -> String)? = nil,
                auditAutoRun: ((String) -> Bool)? = nil) {
        self.id = id
        self.summary = summary
        self.effect = effect
        self.build = build
        self.nativeRun = nativeRun
        self.preview = preview
        self.transform = transform
        self.auditAutoRun = auditAutoRun
    }
}

public enum ToolError: Error, CustomStringConvertible {
    case missingArg(String)
    case badArg(String)
    public var description: String {
        switch self {
        case .missingArg(let k): return "missing required argument: \(k)"
        case .badArg(let m): return m
        }
    }
}

private func req(_ a: [String: String], _ k: String) throws -> String {
    guard let v = a[k], !v.isEmpty else { throw ToolError.missingArg(k) }
    return v
}
private func opt(_ a: [String: String], _ k: String, _ def: String) -> String { a[k] ?? def }

/// A blank/whitespace-only notify body used to exit 0 with no visible failure
/// (mail.notify reported success on an empty body) - e.g. `body="$(cat missing_file)"` expanding to "". Internal, not
/// private: HarnessToolsTests exercises this directly, no HarnessConfig/owner
/// email needed.
func validatedNotifyBody(_ raw: String) throws -> String {
    guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw ToolError.badArg("body is empty - refusing to send a blank notification (use body-file= for large content)")
    }
    return raw
}

/// Build the attachments argv item for mail.draft / mail.send: a comma-separated
/// `attachments=` list of POSIX paths becomes a linefeed-joined string the
/// embedded AppleScript splits and attaches. Empty when none given.
private func attachmentsArg(_ a: [String: String]) -> String {
    let raw = a["attachments"] ?? ""
    return raw.split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
}

/// The shared message-matching criteria, in the positional order the embedded
/// AppleScripts expect (argv items 3…13). `mail.audit` (read), `mail.delete`,
/// `mail.move`, and the preview counter all consume the SAME order, change it
/// here and in `mailCriteriaParse` together.
private let criteriaKeys = [
    "from", "to", "before", "after", "olderThan",
    "minSize", "maxSize", "subject", "subjectContains", "status", "hasAttachment",
]
private func criteriaArgv(_ a: [String: String]) -> [String] {
    criteriaKeys.map { k in
        let v = opt(a, k, "")
        // Convert size criteria MB → bytes HERE (Swift Double is locale-agnostic);
        // AppleScript `as real` on "0.1" fails on a comma-locale Mac.
        if (k == "minSize" || k == "maxSize"), !v.isEmpty, let mb = Double(v) {
            return String(Int(mb * 1_048_576))
        }
        return v
    }
}
private func hasAnyCriterion(_ a: [String: String]) -> Bool {
    criteriaKeys.contains { !(a[$0] ?? "").isEmpty }
}
/// The trimmed `[subject, subjectContains, from, messageId]` selector tuple every
/// newest-match mail script consumes at argv 3…6. Whitespace-only collapses to ""
/// so a "  " can't slip through as a two-space substring match (a blank subjectContains is rejected, not matched). `messageId=`
/// pins ONE exact message (an id from `mail.messageId`), overriding the
/// newest-match logic so a recurring-subject thread can be disambiguated (a messageId selector for mail.body/open).
private func selectorArgv(_ a: [String: String]) -> [String] {
    ["subject", "subjectContains", "from", "messageId"].map {
        opt(a, $0, "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
/// Mail tools that act on a single message need at least one selector: exact
/// `messageId=` (pins one message), or `subject=` / `subjectContains=` / `from=`
/// (newest match - the AppleScript matcher supports from-only). One place owns the
/// message. (blank subjectContains rejected, messageId selects one exact message)
private func reqMessageSelector(_ a: [String: String]) throws {
    guard selectorArgv(a).contains(where: { !$0.isEmpty }) else {
        throw ToolError.missingArg("one of: messageId= / subject= / subjectContains= / from=")
    }
}
/// Assemble the positional argv `[account, mailbox, <criteria 3…13>]` every mail
/// script consumes, ONE place owns the account/mailbox prefix + criteria order,
/// so the preview/match call sites can't drift on the mailbox default.
private func criteriaCall(_ a: [String: String], defaultMailbox: String = "") -> [String] {
    [a["account"] ?? "", a["mailbox"] ?? defaultMailbox] + criteriaArgv(a)
}
private let criteriaHelp =
    "from / to / before=YYYY-MM-DD / after / olderThan=Ndays / minSize=MB / maxSize=MB / subject / subjectContains / status=unread|read / hasAttachment"
/// Mail flag colour name → AppleScript `flag index` (−1 = none, 0…6 = colours).
/// Empty string ⇒ leave the colour unset (just toggle flagged status).
private func flagColorIndex(_ color: String?) -> String {
    switch (color ?? "").lowercased() {
    case "red":            return "0"
    case "orange":         return "1"
    case "yellow":         return "2"
    case "green":          return "3"
    case "blue":           return "4"
    case "purple":         return "5"
    case "gray", "grey":   return "6"
    default:               return ""
    }
}

/// Parse a "count|kilobytes" reply from the preview/count script into a
/// human string. AppleScript stringifies reals with the locale separator, so
/// the script returns integers only.
private func formatImpact(_ output: String, suffix: String = "") -> String? {
    let parts = output.split(separator: "|").map(String.init)
    guard parts.count == 2, let c = Int(parts[0]), let kb = Int(parts[1]) else { return nil }
    return String(format: "%d message(s), %.1f MB", c, Double(kb) / 1024.0) + suffix
}

/// RFC Message-IDs of `mailbox` messages matching `criteria`, the SAME matcher
/// mail.audit/delete/move use. The Gmail IMAP archive path needs Message-IDs to
/// target each message server-side. Module-internal: `MailArchiveService` is the
/// only caller. `ok == false` ⇒ osascript failed and its error is surfaced.
func mailMatchingMessageIDs(account: String, mailbox: String, criteria: [String: String])
    -> (ok: Bool, ids: [String], error: String) {
    let argv = [account, mailbox] + criteriaArgv(criteria)
    let r = OSAScript.run(messageIDsScript, argv)
    guard r.ok else { return (false, [], r.error) }
    let ids = r.output
        .split(separator: "\n")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    return (true, ids, "")
}

public enum Tools {
    public static let all: [Tool] = [
        mailAccounts, mailHeaders, mailAudit, mailSearch, mailBody, mailOpen, mailMessageId, mailThread,
        mailDraft, mailSend, mailNotify, imessageNotify, mailReply, mailReplyAll, mailForward,
        mailDelete, mailMove, mailArchive, mailFlag, mailJunk,
        calFind, calUpdate, calAdd, calDelete,
        reminderLists, reminderFind, reminderAdd, reminderAddList, reminderRenameList,
        reminderUpdate, reminderComplete, reminderDelete, reminderDeleteList, reminderClearCompleted,
        noteList, noteFind, noteRead, noteAdd, noteOpen, noteUpdate, noteDelete,
        contactFind, contactAdd, imessageSend, imessageRead, finderReveal, appQuit,
        howItWorks,
    ] + PhotosTools.all + AutomationTools.all + AskTools.all
    public static func find(_ id: String) -> Tool? { all.first { $0.id == id } }

    // MARK: Mail

    public static let mailAccounts = Tool(
        id: "mail.accounts",
        summary: "List every Mail.app account and its mailboxes. Read-only - CALL THIS FIRST to learn the exact account=/mailbox= names the other mail tools need (don't guess them).",
        effect: .read,
        build: { _ in (accountsScript, []) }
    )

    public static let mailHeaders = Tool(
        id: "mail.headers",
        summary: "List date|from|subject of a mailbox (account, mailbox, [limit=0 = ALL - pass a limit to avoid dumping a huge mailbox]). Read-only.",
        effect: .read,
        build: { a in (mailHeadersScript, [try req(a, "account"), try req(a, "mailbox"), opt(a, "limit", "0")]) }
    )

    public static let mailAudit = Tool(
        id: "mail.audit",
        summary: "Per-message size+sender of a mailbox (account, mailbox, [limit=0 = ALL], criteria optional + any of: \(criteriaHelp)). Read-only - space audit / delete-move dry-run.",
        effect: .read,
        build: { a in
            (mailAuditScript, [try req(a, "account"), try req(a, "mailbox")] + criteriaArgv(a) + [opt(a, "limit", "0")])
        }
    )

    public static let mailSearch = Tool(
        id: "mail.search",
        summary: "Search mail WITHOUT naming each box: account=all|<name> (default all), mailbox=all|<name> (default all), + ≥1 of: \(criteriaHelp), [limit=50]. Read-only. One line per hit: account/mailbox || date || size || from || subject.",
        effect: .read,
        build: { a in
            guard hasAnyCriterion(a) else { throw ToolError.missingArg("at least one filter: \(criteriaHelp)") }
            return (searchScript, [opt(a, "account", "all"), opt(a, "mailbox", "all")] + criteriaArgv(a) + [opt(a, "limit", "50")])
        }
    )

    public static let mailBody = Tool(
        id: "mail.body",
        summary: "Read the cleaned body text of a message (account, mailbox, and ONE of: messageId= to pin the EXACT message from mail.messageId / subject= exact / subjectContains= / from= = newest from that sender). On a recurring-subject thread, list ids with mail.messageId then pass messageId= to read a specific one. Read-only - for drafting replies.",
        effect: .read,
        build: { a in
            try reqMessageSelector(a)
            return (bodyScript, [try req(a, "account"), try req(a, "mailbox")] + selectorArgv(a))
        },
        transform: { MailBody.clean($0) }
    )

    public static let mailOpen = Tool(
        id: "mail.open",
        summary: "Open a message in Mail.app and bring it to the front (account, mailbox, and ONE of: messageId= to pin the EXACT message from mail.messageId / subject= exact / subjectContains= / from= = newest from that sender). Read-only - only displays the message (e.g. to view attachments a text body can't show). Use after mail.search to surface a message for the human.",
        effect: .read,
        build: { a in
            try reqMessageSelector(a)
            return (openMessageScript, [try req(a, "account"), try req(a, "mailbox")] + selectorArgv(a))
        }
    )

    public static let mailMessageId = Tool(
        id: "mail.messageId",
        summary: "Print the bare RFC Message-ID(s) of matching messages, one per line (account, mailbox, + ≥1 of: \(criteriaHelp)). Read-only. Wrap an id as url=\"message://%3C<id>%3E\" to link a calendar event (cal.add/cal.update) back to the source mail.",
        effect: .read,
        build: { a in
            guard hasAnyCriterion(a) else { throw ToolError.missingArg("at least one filter: \(criteriaHelp)") }
            return (messageIDsScript, [try req(a, "account"), try req(a, "mailbox")] + criteriaArgv(a))
        }
    )

    public static let mailThread = Tool(
        id: "mail.thread",
        summary: "Read a whole conversation thread in ONE call: sender + Message-ID + a short snippet for every message sharing the subject, chronological (account, mailbox, subjectContains= the thread's core subject WITHOUT Re:/Fwd: [or subject= exact], [from], [limit=20]). Read-only. Cheaper than N mail.body calls to survey a multi-message thread; pass a returned Message-ID to mail.body messageId= to read one in full.",
        effect: .read,
        build: { a in
            let subj = opt(a, "subject", "").trimmingCharacters(in: .whitespacesAndNewlines)
            let sc = opt(a, "subjectContains", "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !subj.isEmpty || !sc.isEmpty else {
                throw ToolError.missingArg("subjectContains= (the thread's core subject) or subject= exact")
            }
            return (threadScript, [try req(a, "account"), try req(a, "mailbox"), subj, sc,
                                   opt(a, "from", "").trimmingCharacters(in: .whitespacesAndNewlines),
                                   opt(a, "limit", "20")])
        },
        transform: { MailThread.format($0) }
    )

    public static let mailDraft = Tool(
        id: "mail.draft",
        summary: "Create a draft (to, subject, body, [attachments=comma-separated POSIX paths], [from=sender email of one of your accounts]).",
        effect: .create,
        build: { a in (draftScript, [try req(a, "to"), try req(a, "subject"), opt(a, "body", ""), attachmentsArg(a), opt(a, "from", "")]) }
    )

    public static let mailSend = Tool(
        id: "mail.send",
        summary: "Send an email (to, subject, body, [attachments=comma-separated POSIX paths], [from=sender email of one of your accounts]). Irreversible -> approval.",
        effect: .destructive,
        build: { a in (sendScript, [try req(a, "to"), try req(a, "subject"), opt(a, "body", ""), attachmentsArg(a), opt(a, "from", "")]) }
    )

    public static let mailNotify = Tool(
        id: "mail.notify",
        summary: "Notify the OWNER: send an email to the configured owner address (Settings → notify email), from their Gmail account. Args: subject, body (non-empty - errors on a blank/whitespace body instead of silently sending nothing). effect=create → runs immediately in Guarded/YOLO (NO approval queue) because it can ONLY reach the owner's own target - low-stakes. For autonomous agents to push you a daily digest or an alert. Errors if no owner email is configured. The recipient comes from config; any `to=` is ignored.",
        effect: .create,
        build: { a in
            let target = HarnessConfig.load().notifyEmail.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty else {
                throw ToolError.missingArg("notify email (set it in Settings → Notifications)")
            }
            let body = try validatedNotifyBody(opt(a, "body", ""))
            return (notifyScript, [try req(a, "subject"), target, body, target, attachmentsArg(a)])
        }
    )

    public static let imessageNotify = Tool(
        id: "imessage.notify",
        summary: "Notify the OWNER by iMessage: send to the configured owner handle (Settings → notify iMessage handle). Args: text. effect=create → runs immediately in Guarded/YOLO (NO approval queue) because it can ONLY reach the owner's own configured handle - low-stakes. The autonomous iMessage push channel for agents/loops (imessage.send stays approval-gated for arbitrary recipients). Errors if no handle is configured. The recipient comes from config; any `to=` is ignored.",
        effect: .create,
        build: { a in
            let handle = (HarnessConfig.load().notifyIMessageHandle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !handle.isEmpty else {
                throw ToolError.missingArg("notify iMessage handle (set it in Settings → Notifications)")
            }
            return (imessageScript, [handle, try req(a, "text")])
        }
    )

    public static let mailReply = Tool(
        id: "mail.reply",
        summary: "Reply to a message - threaded + quoted (account, mailbox, ONE of: messageId= to pin the EXACT message from mail.messageId / subject= exact / subjectContains= / from= = newest from that sender, body). On a recurring-subject thread pass messageId= to reply to a specific message. Irreversible -> approval.",
        effect: .destructive,
        build: { a in
            try reqMessageSelector(a)
            return (replyScript, [try req(a, "account"), try req(a, "mailbox")] + selectorArgv(a)
                                  + [try req(a, "body"), "0"])
        }
    )

    public static let mailReplyAll = Tool(
        id: "mail.replyAll",
        summary: "Reply-all to the newest matching message - threaded + quoted (same args as mail.reply). Irreversible -> approval.",
        effect: .destructive,
        build: { a in
            try reqMessageSelector(a)
            return (replyScript, [try req(a, "account"), try req(a, "mailbox")] + selectorArgv(a)
                                  + [try req(a, "body"), "1"])
        }
    )

    public static let mailForward = Tool(
        id: "mail.forward",
        summary: "Forward a message to a new recipient (account, mailbox, ONE of: messageId= to pin the EXACT message from mail.messageId / subject= exact / subjectContains= / from= = newest from that sender, to, [body]). On a recurring-subject thread pass messageId= to forward a specific message. Irreversible -> approval.",
        effect: .destructive,
        build: { a in
            try reqMessageSelector(a)
            return (forwardScript, [try req(a, "account"), try req(a, "mailbox")] + selectorArgv(a)
                                    + [try req(a, "to"), opt(a, "body", "")])
        }
    )

    public static let mailDelete = Tool(
        id: "mail.delete",
        summary: "Move messages to Trash by criteria (account, mailbox, ≥1 of: \(criteriaHelp)). Approval.",
        effect: .destructive,
        build: { a in
            guard hasAnyCriterion(a) else { throw ToolError.missingArg("at least one filter: \(criteriaHelp)") }
            return (deleteScript, [try req(a, "account"), try req(a, "mailbox")] + criteriaArgv(a))
        },
        preview: { a in
            let r = OSAScript.run(countScript, criteriaCall(a))
            return r.ok ? formatImpact(r.output) : nil
        }
    )

    public static let mailMove = Tool(
        id: "mail.move",
        summary: "Move matching messages to another folder (account, mailbox, dest, ≥1 of: \(criteriaHelp)). Reversible; Approval.",
        effect: .destructive,
        build: { a in
            _ = try req(a, "dest")
            guard hasAnyCriterion(a) else { throw ToolError.missingArg("at least one filter: \(criteriaHelp)") }
            return (moveScript, [try req(a, "account"), try req(a, "mailbox")] + criteriaArgv(a) + [try req(a, "dest")])
        },
        preview: { a in
            let r = OSAScript.run(countScript, criteriaCall(a))
            return r.ok ? formatImpact(r.output, suffix: " → \(a["dest"] ?? "?")") : nil
        }
    )

    public static let mailArchive = Tool(
        id: "mail.archive",
        summary: "Archive matching messages out of a mailbox (account, [mailbox=INBOX], ≥1 of: \(criteriaHelp)). Gmail removes \\Inbox over IMAP (transparent); other accounts move to \"Archive\". Approval.",
        effect: .destructive,
        build: { a in
            _ = try req(a, "account")
            guard hasAnyCriterion(a) else { throw ToolError.missingArg("at least one filter: \(criteriaHelp)") }
            return ("", [])          // native, routing decided in MailArchiveService
        },
        nativeRun: { a in try MailArchiveService.archive(args: a) },
        preview: { a in
            let r = OSAScript.run(countScript, criteriaCall(a, defaultMailbox: "INBOX"))
            guard r.ok else { return nil }
            return formatImpact(r.output, suffix: " → \(MailArchiveService.destinationLabel(account: a["account"] ?? ""))")
        }
    )

    public static let mailFlag = Tool(
        id: "mail.flag",
        summary: "Flag (or unflag) matching messages (account, mailbox, ≥1 of: \(criteriaHelp), [flag=true|false], [color=red|orange|yellow|green|blue|purple|gray]). Reversible; Approval.",
        effect: .destructive,
        build: { a in
            guard hasAnyCriterion(a) else { throw ToolError.missingArg("at least one filter: \(criteriaHelp)") }
            let flagOn = (opt(a, "flag", "true").lowercased() == "false") ? "0" : "1"
            return (flagScript, [try req(a, "account"), try req(a, "mailbox")] + criteriaArgv(a) + [flagOn, flagColorIndex(a["color"])])
        },
        preview: { a in
            let r = OSAScript.run(countScript, criteriaCall(a))
            guard r.ok else { return nil }
            let verb = (opt(a, "flag", "true").lowercased() == "false") ? "unflag" : "flag"
            let color = flagColorIndex(a["color"]).isEmpty ? "" : " \(a["color"]!.lowercased())"
            return formatImpact(r.output, suffix: " → \(verb)\(color)")
        }
    )

    public static let mailJunk = Tool(
        id: "mail.junk",
        summary: "Mark (or unmark) matching messages as junk/spam (account, mailbox, ≥1 of: \(criteriaHelp), [junk=true|false]). Reversible; Approval.",
        effect: .destructive,
        build: { a in
            guard hasAnyCriterion(a) else { throw ToolError.missingArg("at least one filter: \(criteriaHelp)") }
            let junkOn = (opt(a, "junk", "true").lowercased() == "false") ? "0" : "1"
            return (junkScript, [try req(a, "account"), try req(a, "mailbox")] + criteriaArgv(a) + [junkOn])
        },
        preview: { a in
            let r = OSAScript.run(countScript, criteriaCall(a))
            guard r.ok else { return nil }
            let verb = (opt(a, "junk", "true").lowercased() == "false") ? "not junk" : "junk"
            return formatImpact(r.output, suffix: " → \(verb)")
        }
    )

    // MARK: Calendar / Reminders / Notes

    public static let calFind = Tool(
        id: "cal.find",
        summary: "List events across ALL calendars incl. iCloud ([days=7] = next 7 days; NEGATIVE days looks into the PAST, e.g. days=-7 = last 7 days, [contains=text]). Read-only - native EventKit (AppleScript can't read iCloud).",
        effect: .read,
        build: { _ in ("", []) },          // native, see nativeRun
        nativeRun: { a in
            let days = Int(opt(a, "days", "7")) ?? 7
            let needle = opt(a, "contains", "")
            return try CalendarService.find(days: days, contains: needle.isEmpty ? nil : needle)
        }
    )

    public static let calUpdate = Tool(
        id: "cal.update",
        summary: "Update the SINGLE event matching contains= within the next N days ([days=14]) - set [title], [location], [notes], [url]. url is a free-form link back to a source (mail: \"message://%3C<Message-ID>%3E\", or any https://, file://...). Native EventKit; refuses on 0 or >1 match.",
        effect: .create,
        build: { a in
            _ = try req(a, "contains")
            return ("", [])                // native, see nativeRun
        },
        nativeRun: { a in
            let days = Int(opt(a, "days", "14")) ?? 14
            func nilIfEmpty(_ k: String) -> String? { let v = opt(a, k, ""); return v.isEmpty ? nil : v }
            return try CalendarService.update(
                contains: try req(a, "contains"), days: days,
                title: nilIfEmpty("title"), location: nilIfEmpty("location"),
                notes: nilIfEmpty("notes"), url: nilIfEmpty("url"))
        }
    )

    // `url` links the event back to its source anywhere in the system: a mail
    // ("message://%3C<Message-ID>%3E" opens it in Mail.app), a web page, a file
    // ("file://…"). A calendar agent that creates an event FROM something should
    // pass that link automatically instead of asking. cal.update sets it too.
    public static let calAdd = Tool(
        id: "cal.add",
        summary: "Create an event (calendar, summary, [days=0], [hour] (0-23; omit ⇒ keeps the current time-of-day), [duration=60], [location], [notes], [url]). url is a free-form link back to a source - when created from an email pass url=\"message://%3C<Message-ID>%3E\" to link the event to the mail (also https://, file://...).",
        effect: .create,
        build: { a in
            (calScript, [try req(a, "calendar"), try req(a, "summary"),
                         opt(a, "days", "0"), opt(a, "hour", ""), opt(a, "duration", "60"),
                         opt(a, "location", ""), opt(a, "notes", ""), opt(a, "url", "")])
        }
    )

    public static let calDelete = Tool(
        id: "cal.delete",
        summary: "Delete the SINGLE event matching contains= within the next N days ([days=14]). Native EventKit; refuses on 0 or >1 match so a vague filter can't delete the wrong event. Irreversible -> approval.",
        effect: .destructive,
        build: { a in
            _ = try req(a, "contains")
            return ("", [])                // native, see nativeRun
        },
        nativeRun: { a in
            let days = Int(opt(a, "days", "14")) ?? 14
            return try CalendarService.delete(contains: try req(a, "contains"), days: days)
        }
    )

    public static let reminderLists = Tool(
        id: "reminder.lists",
        summary: "List every Reminders list - FLAT, groups/folders INCLUDED (AppleScript hides grouped lists; EventKit sees them) - with active + completed counts. Read-only. CALL THIS FIRST to learn the exact list= names. One line per list: TITLE || active=N || done=M.",
        effect: .read,
        build: { _ in ("", []) },          // native, see nativeRun
        nativeRun: { _ in try RemindersService.listAll() }
    )

    public static let reminderFind = Tool(
        id: "reminder.find",
        summary: "List reminders ([list=<name>] for one list else all, [includeCompleted=true], [limit=50]). Read-only - native EventKit (sees grouped lists too). One line per reminder: list || todo|done || due || name.",
        effect: .read,
        build: { _ in ("", []) },          // native, see nativeRun
        nativeRun: { a in
            let inc = opt(a, "includeCompleted", "").lowercased() == "true"
            let limit = Int(opt(a, "limit", "50")) ?? 50
            let list = opt(a, "list", "")
            return try RemindersService.find(list: list.isEmpty ? nil : list, includeCompleted: inc, limit: limit)
        }
    )

    public static let reminderAdd = Tool(
        id: "reminder.add",
        summary: "Create a reminder (name, [list], [due=YYYY-MM-DD or \"YYYY-MM-DD HH:MM\"], [notes]). Targets the named list (default: the Reminders default list). Native EventKit (reaches grouped lists, no AppleEvent timeout; a timed due gets an alarm). Reversible, runs immediately (no approval).",
        effect: .create,
        build: { a in _ = try req(a, "name"); return ("", []) },   // native, see nativeRun
        nativeRun: { a in
            let list = opt(a, "list", "")
            return try RemindersService.add(name: try req(a, "name"),
                                            list: list.isEmpty ? nil : list,
                                            due: opt(a, "due", ""),
                                            notes: opt(a, "notes", ""))
        }
    )

    public static let reminderAddList = Tool(
        id: "reminder.addList",
        summary: "Create a Reminders list (name). No-op if a list with that name already exists (won't create a duplicate). Use before reminder.add when the target list doesn't exist yet.",
        effect: .create,
        build: { a in (reminderAddListScript, [try req(a, "name")]) }
    )

    public static let reminderRenameList = Tool(
        id: "reminder.renameList",
        summary: "Rename a Reminders list (from=<current name>, to=<new name>). Reversible. Errors if no list named from= exists.",
        effect: .create,
        build: { a in (reminderRenameListScript, [try req(a, "from"), try req(a, "to")]) }
    )

    public static let reminderUpdate = Tool(
        id: "reminder.update",
        summary: "Set a new due date on the SINGLE incomplete reminder whose name contains `name` (due=YYYY-MM-DD or \"YYYY-MM-DD HH:MM\", [list=<name>] to scope). Refuses on 0 or >1 match. Native EventKit (reaches grouped lists); shifts existing alarms with the due date. Reversible, runs immediately (no approval).",
        effect: .create,
        build: { a in
            _ = try req(a, "name"); _ = try req(a, "due")
            return ("", [])                // native - see nativeRun
        },
        nativeRun: { a in
            let list = opt(a, "list", "")
            return try RemindersService.update(name: try req(a, "name"),
                                               list: list.isEmpty ? nil : list,
                                               due: try req(a, "due"))
        }
    )

    public static let reminderComplete = Tool(
        id: "reminder.complete",
        summary: "Mark reminder(s) whose name contains `name` complete (or [complete=false] to reopen), in [list=<name>] or - if list= omitted - EVERY match across ALL lists. Keep `name` specific. Reversible, runs immediately (no approval).",
        effect: .create,
        build: { a in
            let done = (opt(a, "complete", "true").lowercased() == "false") ? "0" : "1"
            return (reminderCompleteScript, [opt(a, "list", ""), try req(a, "name"), done])
        }
    )

    public static let reminderDelete = Tool(
        id: "reminder.delete",
        summary: "Delete reminder(s) whose name contains `name`, in [list=<name>] or all lists. Irreversible -> approval.",
        effect: .destructive,
        build: { a in (reminderDeleteScript, [opt(a, "list", ""), try req(a, "name")]) }
    )

    public static let reminderDeleteList = Tool(
        id: "reminder.deleteList",
        summary: "Delete a Reminders list AND every reminder in it (name) - native EventKit, so it reaches grouped/archived lists AppleScript can't. Deletes all lists sharing that exact title. Irreversible -> approval.",
        effect: .destructive,
        build: { a in _ = try req(a, "name"); return ("", []) },   // native, see nativeRun
        nativeRun: { a in try RemindersService.deleteList(name: try req(a, "name")) },
        preview: { a in
            let name = opt(a, "name", "")
            guard !name.isEmpty else { return nil }
            return "Deletes list \"\(name)\" and its \(RemindersService.listCount(name: name)) reminder(s) - irreversible."
        }
    )

    public static let reminderClearCompleted = Tool(
        id: "reminder.clearCompleted",
        summary: "Delete COMPLETED reminders only, in [list=<name>] or across all lists - native EventKit (sees grouped lists). Active reminders are NEVER touched. Irreversible -> approval.",
        effect: .destructive,
        build: { _ in ("", []) },          // native, see nativeRun
        nativeRun: { a in
            let list = opt(a, "list", "")
            return try RemindersService.clearCompleted(list: list.isEmpty ? nil : list)
        },
        preview: { a in
            let list = opt(a, "list", "")
            let scope = list.isEmpty ? "all lists" : "list \"\(list)\""
            return "Deletes \(RemindersService.completedCount(list: list.isEmpty ? nil : list)) completed reminder(s) from \(scope) - active ones untouched, irreversible."
        }
    )

    // MARK: Notes

    public static let noteList = Tool(
        id: "note.list",
        summary: "List Notes folders with their note count. Read-only - discovery for note.find/add.",
        effect: .read,
        build: { _ in (noteListScript, []) }
    )

    public static let noteFind = Tool(
        id: "note.find",
        summary: "List notes, optionally filtered by name and/or body substring ([name], [body], [limit=30]). Case-insensitive. With no name/body it lists every note (bounded by limit) - the way to browse all notes. Read-only. One line per hit: folder || name || modified.",
        effect: .read,
        build: { a in
            (noteFindScript, [opt(a, "name", ""), opt(a, "body", ""), opt(a, "limit", "30")])
        }
    )

    public static let noteRead = Tool(
        id: "note.read",
        summary: "Read the plain-text body of the SINGLE note whose name contains `name` (case-insensitive substring; refuses on 0 or >1 match so a vague filter can't read the wrong note). Read-only. Use note.find first to pin an exact title.",
        effect: .read,
        build: { a in (noteReadScript, [try req(a, "name")]) }
    )

    public static let noteAdd = Tool(
        id: "note.add",
        summary: "Create a note (title, body). The title is auto-bolded. `body` is rendered as HTML: use <b>, <i>, <br>, <ul><li>...</li></ul> for structure (NOT markdown, NOT plain-text \"- \" bullets - those land as literal text). Plain-text newlines are converted to <br> as a fallback, so multi-line plain text still keeps its line breaks. Escape literal <, >, & in non-HTML text yourself.",
        effect: .create,
        // body is HTML (see the note script). Convert literal newlines to <br> so a
        // caller that passes plain text still gets line breaks instead of one
        // collapsed block, HTML treats raw newlines as whitespace.
        build: { a in (noteScript, [try req(a, "title"), opt(a, "body", "").replacingOccurrences(of: "\n", with: "<br>")]) }
    )

    public static let noteOpen = Tool(
        id: "note.open",
        summary: "Open Notes.app and show the first note whose name contains `name` (case-insensitive substring). Read-only - only brings the app/note to the front. Use after note.add to surface a note for the human.",
        effect: .read,
        build: { a in (noteOpenScript, [try req(a, "name")]) }
    )

    public static let noteUpdate = Tool(
        id: "note.update",
        summary: "Update the SINGLE note whose name contains `name` (refuses on 0 or >1 match so a vague filter can't hit the wrong note). Provide ≥1 of: [append] (HTML appended to the body - the safe additive option), [body] (HTML that REPLACES the body, title kept). HTML rules as in note.add; newlines → <br>.",
        effect: .create,
        build: { a in
            guard !opt(a, "append", "").isEmpty || !opt(a, "body", "").isEmpty else {
                throw ToolError.missingArg("append or body")
            }
            func br(_ k: String) -> String { opt(a, k, "").replacingOccurrences(of: "\n", with: "<br>") }
            return (noteUpdateScript, [try req(a, "name"), br("append"), br("body")])
        }
    )

    public static let noteDelete = Tool(
        id: "note.delete",
        summary: "Delete every note whose name contains `name` (case-insensitive substring). Moves to Notes → Recently Deleted (recoverable ~30 days). The preview lists exactly which notes match - keep `name` specific so it can't sweep more than intended. Approval.",
        effect: .destructive,
        build: { a in (noteDeleteScript, [try req(a, "name")]) },
        preview: { a in
            let q = opt(a, "name", "")
            guard !q.isEmpty else { return nil }
            let r = OSAScript.run(noteMatchNamesScript, [q])
            guard r.ok else { return nil }
            let names = r.output.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            if names.isEmpty { return "0 note(s)" }
            let shown = names.prefix(5).joined(separator: ", ")
            return "\(names.count) note(s): \(shown)" + (names.count > 5 ? "..." : "")
        }
    )

    // MARK: Contacts / Messages / Finder

    public static let contactFind = Tool(
        id: "contact.find",
        summary: "Find people by [query] (name substring) and/or [email] (email substring); ≥1 required. email-only scans the whole address book (slower). [limit=20]. Read-only. One line per hit: name || org || emails || phones. Use to resolve a sender to a known contact.",
        effect: .read,
        build: { a in
            guard !opt(a, "query", "").isEmpty || !opt(a, "email", "").isEmpty else {
                throw ToolError.missingArg("query or email")
            }
            return (contactFindScript, [opt(a, "query", ""), opt(a, "email", ""), opt(a, "limit", "20")])
        }
    )

    public static let contactAdd = Tool(
        id: "contact.add",
        summary: "Create a contact (one of first/last/name required; [email], [phone], [org]). `name` is stored AS-IS in the first-name field (no auto-split) - for a full name pass first= and last= separately.",
        effect: .create,
        build: { a in
            guard !opt(a, "first", "").isEmpty || !opt(a, "last", "").isEmpty || !opt(a, "name", "").isEmpty else {
                throw ToolError.missingArg("first, last, or name")
            }
            return (contactAddScript, [opt(a, "first", ""), opt(a, "last", ""), opt(a, "name", ""),
                                       opt(a, "email", ""), opt(a, "phone", ""), opt(a, "org", "")])
        }
    )

    public static let imessageSend = Tool(
        id: "imessage.send",
        summary: "Send an iMessage to a recipient (to=<phone or email>, text) - iMessage service only, NO green-bubble SMS fallback. Irreversible -> approval. NOTE: Messages scripting is version-sensitive; verify once before relying on it.",
        effect: .destructive,
        build: { a in (imessageScript, [try req(a, "to"), try req(a, "text")]) }
    )

    public static let imessageRead = Tool(
        id: "imessage.read",
        summary: "Read recent INBOUND iMessages from Messages' chat.db (the inbound side has no AppleScript). Args: [from=<handle>], [since=<minutes>], [contains=<text>], [limit=50]. One line per message: date || handle || text. Read-only. Requires Full Disk Access (chat.db is TCC-protected); errors clearly if not granted.",
        effect: .read,
        build: { _ in ("", []) },          // native, see nativeRun
        nativeRun: { a in
            let msgs = try MessagesDB.recentInbound(
                from: a["from"], sinceMinutes: Int(a["since"] ?? ""),
                contains: a["contains"], limit: Int(a["limit"] ?? "") ?? 50)
            guard !msgs.isEmpty else { return "(no matching inbound messages)" }
            return msgs.map { "\($0.date) || \($0.handle) || \($0.text)" }.joined(separator: "\n")
        }
    )

    public static let finderReveal = Tool(
        id: "finder.reveal",
        summary: "Reveal a file/folder in Finder and bring it forward (path = POSIX path). Read-only (no file change).",
        effect: .read,
        build: { a in (finderRevealScript, [try req(a, "path")]) }
    )

    public static let appQuit = Tool(
        id: "app.quit",
        summary: "Quit one of the harness apps when it's no longer needed (name = Mail | Contacts | Calendar | Notes | Messages | Reminders, case-insensitive). Graceful quit - the app saves / prompts on unsaved work; no-op if it isn't running. Reversible (it relaunches on next use). Use to leave no app open after a batch, e.g. quit Mail after triage.",
        effect: .create,
        build: { a in
            let name = try req(a, "name")
            guard let canonical = quittableApps.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw ToolError.badArg("app.quit name must be one of: \(quittableApps.joined(separator: ", ")) - got \"\(name)\"")
            }
            return (appQuitScript, [canonical])
        }
    )

}

// MARK: - Embedded AppleScripts

// AppleScript ignores indentation, so the shared fragments below are composed
// into each script by interpolation regardless of nesting depth.

/// Parses criteria argv items 3…13 into matcher variables. `olderThan=N` sets a
/// relative `beforeDate` of (now − N days).
private let mailCriteriaParse = """
	set fromQ to item 3 of argv
	set toQ to item 4 of argv
	set beforeQ to item 5 of argv
	set afterQ to item 6 of argv
	set olderQ to item 7 of argv
	set minMB to item 8 of argv
	set maxMB to item 9 of argv
	set subjQ to item 10 of argv
	set scQ to item 11 of argv
	set statusQ to item 12 of argv
	set hasAttQ to item 13 of argv
	set minBytes to 0
	if minMB is not "" then set minBytes to (minMB as real)
	set maxBytes to 0
	if maxMB is not "" then set maxBytes to (maxMB as real)
	set beforeDate to missing value
	if beforeQ is not "" then set beforeDate to my parseISO(beforeQ)
	set afterDate to missing value
	if afterQ is not "" then set afterDate to my parseISO(afterQ)
	if olderQ is not "" then set beforeDate to ((current date) - ((olderQ as integer) * days))
"""

/// Captures `msgs` (refs, for per-message to/attachment lookups + deletion) and
/// the batched property arrays (the fast `X of (every message of mb)` form).
/// Read-status is only fetched when a status filter is set; recipients and
/// attachments are looked up per-message in the matcher, only when used.
private let mailCriteriaFetch = """
		set msgs to (every message of mb)
		set theSizes to (message size of (every message of mb))
		set theSenders to (sender of (every message of mb))
		set theSubjects to (subject of (every message of mb))
		set theDates to (date received of (every message of mb))
		set theReads to {}
		if statusQ is not "" then set theReads to (read status of (every message of mb))
"""

/// Sets `ok` for message index `i` against every supplied criterion (AND).
private let mailCriteriaMatch = """
			set ok to true
			if fromQ is not "" and ((item i of theSenders) does not contain fromQ) then set ok to false
			if ok and subjQ is not "" and ((item i of theSubjects) is not subjQ) then set ok to false
			if ok and scQ is not "" and ((item i of theSubjects) does not contain scQ) then set ok to false
			if ok and minBytes > 0 and ((item i of theSizes) < minBytes) then set ok to false
			if ok and maxBytes > 0 and ((item i of theSizes) > maxBytes) then set ok to false
			if ok and beforeDate is not missing value and not ((item i of theDates) < beforeDate) then set ok to false
			if ok and afterDate is not missing value and not ((item i of theDates) > afterDate) then set ok to false
			if ok and statusQ is "unread" and ((item i of theReads) is true) then set ok to false
			if ok and statusQ is "read" and ((item i of theReads) is false) then set ok to false
			if ok and toQ is not "" then
				set okTo to false
				try
					repeat with rcpt in (to recipients of (item i of msgs))
						if (address of rcpt) contains toQ then set okTo to true
					end repeat
				end try
				if not okTo then set ok to false
			end if
			if ok and hasAttQ is not "" then
				set nAtt to 0
				try
					set nAtt to (count of mail attachments of (item i of msgs))
				end try
				if nAtt is 0 then set ok to false
			end if
"""

private let parseISOHandler = """
on parseISO(s)
	set y to (text 1 thru 4 of s) as integer
	set mo to (text 6 thru 7 of s) as integer
	set d to (text 9 thru 10 of s) as integer
	set dt to current date
	set time of dt to 0
	set day of dt to 1
	set year of dt to y
	set month of dt to mo
	set day of dt to d
	return dt
end parseISO
"""

private let resolveMailbox = """
		set theAccount to (first account whose name is acctName)
		set mb to missing value
		repeat with m in (every mailbox of theAccount)
			if (name of m) is mbName then set mb to (contents of m)
		end repeat
		if mb is missing value then error "mailbox not found: " & mbName
"""

// mail.accounts, discovery. Lists each account and its mailbox names so an
// agent (especially over MCP, which can't shell osascript) never has to guess.
private let accountsScript = """
on run argv
	tell application "Mail"
		set out to ""
		repeat with a in accounts
			set out to out & "ACCOUNT: " & (name of a) & linefeed
			repeat with m in (every mailbox of a)
				try
					set out to out & "  " & (name of m) & linefeed
				end try
			end repeat
		end repeat
		return out
	end tell
end run
"""

private let mailHeadersScript = """
on run argv
	set acctName to item 1 of argv
	set mbName to item 2 of argv
	set lim to (item 3 of argv) as integer
	tell application "Mail"
\(resolveMailbox)
		set theSenders to (sender of (every message of mb))
		set theSubjects to (subject of (every message of mb))
		set theDates to (date received of (every message of mb))
		set n to (count of theSenders)
		if lim > 0 and lim < n then set n to lim
		set acc to {}
		repeat with i from 1 to n
			set end of acc to ((item i of theDates) as string) & " || " & (item i of theSenders) & " || " & (item i of theSubjects)
		end repeat
		set AppleScript's text item delimiters to linefeed
		return acc as string
	end tell
end run
"""

// mail.audit, read-only. argv: account, mailbox, <criteria 3-13>, limit(14).
private let mailAuditScript = """
on run argv
	set acctName to item 1 of argv
	set mbName to item 2 of argv
\(mailCriteriaParse)
	set lim to (item 14 of argv) as integer
	tell application "Mail"
\(resolveMailbox)
\(mailCriteriaFetch)
		set acc to {}
		repeat with i from 1 to (count of msgs)
\(mailCriteriaMatch)
			if ok then set end of acc to ((item i of theDates) as string) & " || " & ((item i of theSizes) as string) & " || " & (item i of theSenders) & " || " & (item i of theSubjects)
			if lim > 0 and (count of acc) = lim then exit repeat
		end repeat
		set AppleScript's text item delimiters to linefeed
		return acc as string
	end tell
end run

\(parseISOHandler)
"""

// mail.search, cross-mailbox / cross-account read. acctQ + mbQ each accept
// "all" (or "") to span every account / every mailbox, so an agent never has to
// enumerate boxes it doesn't know the names of. Same criteria matcher as audit;
// each hit is prefixed with "account/mailbox" so the source is unambiguous.
// argv: account(1), mailbox(2), <criteria 3-13>, limit(14). Heavy when fully
// unscoped (Gmail "All Mail" holds everything), always pass a criterion + cap.
private let searchScript = """
on run argv
	set acctQ to item 1 of argv
	set mbQ to item 2 of argv
\(mailCriteriaParse)
	set lim to (item 14 of argv) as integer
	tell application "Mail"
		if acctQ is "all" or acctQ is "" then
			set accts to (every account)
		else
			set accts to {(first account whose name is acctQ)}
		end if
		set acc to {}
		repeat with theAccount in accts
			set aName to (name of theAccount)
			repeat with mb in (every mailbox of theAccount)
				set mbName to (name of mb)
				if mbQ is "all" or mbQ is "" or mbName is mbQ then
					try
\(mailCriteriaFetch)
						repeat with i from 1 to (count of msgs)
\(mailCriteriaMatch)
							if ok then set end of acc to aName & "/" & mbName & " || " & ((item i of theDates) as string) & " || " & ((item i of theSizes) as string) & " || " & (item i of theSenders) & " || " & (item i of theSubjects)
							if lim > 0 and (count of acc) ≥ lim then exit repeat
						end repeat
					end try
				end if
				if lim > 0 and (count of acc) ≥ lim then exit repeat
			end repeat
			if lim > 0 and (count of acc) ≥ lim then exit repeat
		end repeat
		set AppleScript's text item delimiters to linefeed
		return acc as string
	end tell
end run

\(parseISOHandler)
"""

// mail.body, returns the raw `content` of the first matching message; the
// Swift side (MailBody.clean via Tool.transform) strips it down.
private let bodyScript = """
on run argv
	set acctName to item 1 of argv
	set mbName to item 2 of argv
	set subjQ to item 3 of argv
	set scQ to item 4 of argv
	set fromQ to item 5 of argv
	set midQ to item 6 of argv
	tell application "Mail"
\(resolveMailbox)
\(findTargetMessage)
		if target is missing value then return "(no matching message)"
		return (content of target)
	end tell
end run
"""

// mail.open, open the NEWEST matching message in Mail.app and surface it (e.g. to
// view attachments a cleaned text body can't show). Same selection as mail.body;
// this is the auditable harness replacement for a raw `open msg` osascript. Read
// effect: it only displays the message, never mutates it.
private let openMessageScript = """
on run argv
	set acctName to item 1 of argv
	set mbName to item 2 of argv
	set subjQ to item 3 of argv
	set scQ to item 4 of argv
	set fromQ to item 5 of argv
	set midQ to item 6 of argv
	tell application "Mail"
\(resolveMailbox)
\(findTargetMessage)
		if target is missing value then return "(no matching message)"
		open target
		activate
		return "OK opened: " & (subject of target)
	end tell
end run
"""

// mail.thread, survey a whole conversation in one call (the mail.thread summary behind alfos_get_thread). Pushes the subject
// filter INTO Mail (`whose subject contains`) so it doesn't pull every message's
// properties, then emits one line per match: `<iso> || <from> || <message-id> ||
// <snippet>`, prefixed by `total=<M>`. Swift (MailThread.format) sorts + formats.
// argv: account, mailbox, subject(exact), subjectContains, from, limit.
private let threadScript = """
on run argv
	set acctName to item 1 of argv
	set mbName to item 2 of argv
	set subjQ to item 3 of argv
	set scQ to item 4 of argv
	set fromQ to item 5 of argv
	set maxN to (item 6 of argv) as integer
	tell application "Mail"
\(resolveMailbox)
		if scQ is not "" then
			set matches to (messages of mb whose subject contains scQ)
		else
			set matches to (messages of mb whose subject is subjQ)
		end if
		set outLines to {"total=" & (count of matches)}
		set shown to 0
		repeat with m in matches
			if fromQ is "" or ((sender of m) contains fromQ) then
				try
					set snip to my flattenText(content of m)
				on error
					set snip to "(body unavailable)"
				end try
				set end of outLines to (my isoStamp(date received of m)) & " || " & (sender of m) & " || " & (message id of m) & " || " & snip
				set shown to shown + 1
				if shown ≥ maxN then exit repeat
			end if
		end repeat
		set AppleScript's text item delimiters to linefeed
		return (outLines as string)
	end tell
end run

on isoStamp(d)
	return (my pad2(year of d, 4)) & "-" & (my pad2((month of d) as integer, 2)) & "-" & (my pad2(day of d, 2)) & " " & (my pad2(hours of d, 2)) & ":" & (my pad2(minutes of d, 2))
end isoStamp
on pad2(n, w)
	set s to (n as integer) as string
	repeat while (length of s) < w
		set s to "0" & s
	end repeat
	return s
end pad2
on flattenText(t)
	if (length of t) > 200 then set t to (text 1 thru 200 of t)
	set AppleScript's text item delimiters to {return, linefeed, tab}
	set parts to text items of t
	set AppleScript's text item delimiters to " "
	set t to (parts as string)
	set AppleScript's text item delimiters to ""
	return t
end flattenText
"""

// argv item 4 = linefeed-joined POSIX attachment paths (empty = none). Attachments
// are added to the message content; Mail needs a brief delay to load each file
// before save/send, otherwise it can drop them.
private let attachSnippet = """
		if (count of argv) ≥ 4 and (item 4 of argv) is not "" then
			set AppleScript's text item delimiters to linefeed
			set attachPaths to text items of (item 4 of argv)
			set AppleScript's text item delimiters to ""
			repeat with p in attachPaths
				tell content of msg to make new attachment with properties {file name:(POSIX file (contents of p) as alias)} at after the last paragraph
			end repeat
			delay 1
		end if
"""

// argv item 5 = sender email (empty = default account). Mail matches it against
// the enabled accounts' addresses; wrapped in try so a bad address falls back to
// the default rather than erroring the whole send.
private let senderSnippet = """
		if (count of argv) ≥ 5 and (item 5 of argv) is not "" then
			try
				set sender of msg to (item 5 of argv)
			end try
		end if
"""

private let draftScript = """
on run argv
	tell application "Mail"
		set msg to (make new outgoing message with properties {subject:(item 2 of argv), content:(item 3 of argv), visible:false})
		tell msg to make new to recipient at end of to recipients with properties {address:(item 1 of argv)}
\(senderSnippet)
\(attachSnippet)
		save msg
		return "OK draft saved"
	end tell
end run
"""

private let sendScript = """
on run argv
	tell application "Mail"
		set msg to (make new outgoing message with properties {subject:(item 2 of argv), content:(item 3 of argv), visible:false})
		tell msg to make new to recipient at end of to recipients with properties {address:(item 1 of argv)}
\(senderSnippet)
\(attachSnippet)
		send msg
		return "OK sent"
	end tell
end run
"""

// argv: [subject, recipient, body, senderEmail]. Sends from the owner's Gmail
// account (set sender) so the digest/alert lands in their inbox as a self-mail.
// argv: [subject, recipient, body, senderEmail, attachments]. Attachments (item 5)
// = linefeed-joined POSIX paths; same delay-before-send caveat as mail.send.
private let notifyScript = """
on run argv
	tell application "Mail"
		set msg to (make new outgoing message with properties {subject:(item 1 of argv), content:(item 3 of argv), visible:false})
		tell msg to make new to recipient at end of to recipients with properties {address:(item 2 of argv)}
		try
			set sender of msg to (item 4 of argv)
		end try
		if (count of argv) ≥ 5 and (item 5 of argv) is not "" then
			set AppleScript's text item delimiters to linefeed
			set attachPaths to text items of (item 5 of argv)
			set AppleScript's text item delimiters to ""
			repeat with p in attachPaths
				tell content of msg to make new attachment with properties {file name:(POSIX file (contents of p) as alias)} at after the last paragraph
			end repeat
			delay 1
		end if
		send msg
		return "OK notify sent to " & (item 2 of argv)
	end tell
end run
"""

// Shared matcher for reply/forward: finds the NEWEST message (max date received)
// whose subject (exact `subjQ` or substring `scQ`) and sender (`fromQ`) match, into
// `target`. Mail's `every message` is in storage order (NOT newest-first), so we
// scan all matches and keep the most recent, a recurring subject must not reply to
// an arbitrary old message.
private let findTargetMessage = """
		set target to missing value
		set bestDate to missing value
		if midQ is not "" then
			-- Pin ONE exact message by RFC Message-ID (an id from mail.messageId), so
			-- a recurring-subject thread can be disambiguated instead of always
			-- returning the newest (a messageId selector pins one exact message). Single query, no full-mailbox scan.
			try
				set target to (first message of mb whose message id is midQ)
			end try
		else
			set theSubjects to (subject of (every message of mb))
			set theSenders to (sender of (every message of mb))
			set theDates to (date received of (every message of mb))
			set msgs to (every message of mb)
			repeat with i from 1 to (count of msgs)
				set ok to true
				if subjQ is not "" and ((item i of theSubjects) is not subjQ) then set ok to false
				if ok and scQ is not "" and ((item i of theSubjects) does not contain scQ) then set ok to false
				if ok and fromQ is not "" and ((item i of theSenders) does not contain fromQ) then set ok to false
				if ok then
					if bestDate is missing value or (item i of theDates) > bestDate then
						set bestDate to (item i of theDates)
						set target to (item i of msgs)
					end if
				end if
			end repeat
		end if
"""

// mail.reply / mail.replyAll, Mail's `reply` verb sets the recipient + threading
// headers (In-Reply-To/References) and the "Re:" subject; with `opening window
// false` it returns an EMPTY body, so we build the quoted original ourselves.
// argv: account, mailbox, subject(exact), subjectContains, from, body, replyAll("1"/"0").
private let replyScript = """
on run argv
	set acctName to item 1 of argv
	set mbName to item 2 of argv
	set subjQ to item 3 of argv
	set scQ to item 4 of argv
	set fromQ to item 5 of argv
	set midQ to item 6 of argv
	set replyBody to item 7 of argv
	set replyAllFlag to item 8 of argv
	tell application "Mail"
\(resolveMailbox)
\(findTargetMessage)
		if target is missing value then error "no matching message to reply to"
		if replyAllFlag is "1" then
			set r to reply target opening window false reply to all true
		else
			set r to reply target opening window false reply to all false
		end if
		set attribution to (return & return & "On " & ((date sent of target) as string) & ", " & (sender of target) & " wrote:" & return)
		set content of r to replyBody & attribution & (content of target)
		send r
		return "OK replied"
	end tell
end run
"""

// mail.forward, Mail's `forward` verb keeps the original as an attachment/quote;
// we set the new recipient and prepend an optional note + a forwarded header.
// argv: account, mailbox, subject(exact), subjectContains, from, messageId, to, body.
private let forwardScript = """
on run argv
	set acctName to item 1 of argv
	set mbName to item 2 of argv
	set subjQ to item 3 of argv
	set scQ to item 4 of argv
	set fromQ to item 5 of argv
	set midQ to item 6 of argv
	set toAddr to item 7 of argv
	set noteText to item 8 of argv
	tell application "Mail"
\(resolveMailbox)
\(findTargetMessage)
		if target is missing value then error "no matching message to forward"
		set f to forward target opening window false
		tell f to make new to recipient at end of to recipients with properties {address:toAddr}
		set attribution to (return & return & "---------- Forwarded message ----------" & return & "From: " & (sender of target) & return & "Subject: " & (subject of target) & return & return)
		set content of f to noteText & attribution & (content of target)
		send f
		return "OK forwarded to " & toAddr
	end tell
end run
"""

// mail.delete, loops until no match remains so ONE approval clears the whole
// batch (deleting mutates the mailbox; stale refs are re-resolved each pass and
// individual failures are swallowed so they can't abort the run).
private let deleteScript = """
on run argv
	set acctName to item 1 of argv
	set mbName to item 2 of argv
\(mailCriteriaParse)
	tell application "Mail"
\(resolveMailbox)
		set totalDeleted to 0
		set passNum to 0
		repeat
			set passNum to passNum + 1
\(mailCriteriaFetch)
			set toDelete to {}
			set errCount to 0
			repeat with i from 1 to (count of msgs)
				try
\(mailCriteriaMatch)
					if ok then set end of toDelete to (item i of msgs)
				on error
					set errCount to errCount + 1
				end try
			end repeat
			if (count of toDelete) is 0 and errCount is 0 then exit repeat
			set didThisPass to 0
			repeat with m in toDelete
				try
					delete m
					set didThisPass to didThisPass + 1
				end try
			end repeat
			set totalDeleted to totalDeleted + didThisPass
			if didThisPass is 0 and errCount is 0 then exit repeat
			if passNum ≥ 30 then exit repeat
		end repeat
		return "OK deleted " & totalDeleted & " message(s) -> Trash"
	end tell
end run

\(parseISOHandler)
"""

// mail.move, same matcher, moves matched messages to `dest`(item 14). Loops
// until none remain, same rationale as delete.
private let moveScript = """
on run argv
	set acctName to item 1 of argv
	set mbName to item 2 of argv
\(mailCriteriaParse)
	set destName to item 14 of argv
	tell application "Mail"
\(resolveMailbox)
		set destMB to missing value
		repeat with m in (every mailbox of theAccount)
			if (name of m) is destName then set destMB to (contents of m)
		end repeat
		if destMB is missing value then error "destination mailbox not found: " & destName
		set totalMoved to 0
		set passNum to 0
		repeat
			set passNum to passNum + 1
\(mailCriteriaFetch)
			set toMove to {}
			set errCount to 0
			repeat with i from 1 to (count of msgs)
				try
\(mailCriteriaMatch)
					if ok then set end of toMove to (item i of msgs)
				on error
					set errCount to errCount + 1
				end try
			end repeat
			if (count of toMove) is 0 and errCount is 0 then exit repeat
			set didThisPass to 0
			repeat with m in toMove
				try
					move m to destMB
					set didThisPass to didThisPass + 1
				end try
			end repeat
			set totalMoved to totalMoved + didThisPass
			if didThisPass is 0 and errCount is 0 then exit repeat
			if passNum ≥ 30 then exit repeat
		end repeat
		return "OK moved " & totalMoved & " message(s) -> " & destName
	end tell
end run

\(parseISOHandler)
"""

// mail.flag, set/clear flagged status on matched messages. argv: account,
// mailbox, <criteria 3-13>, flag(14: "1"/"0"), colorIndex(15: "" or 0-6).
// Single pass: flagging doesn't change mailbox membership, so the matched set is
// stable (unlike delete/move). Setting `flag index` also raises flagged status.
private let flagScript = """
on run argv
	set acctName to item 1 of argv
	set mbName to item 2 of argv
\(mailCriteriaParse)
	set flagVal to item 14 of argv
	set colorIdx to item 15 of argv
	tell application "Mail"
\(resolveMailbox)
\(mailCriteriaFetch)
		set n to 0
		repeat with i from 1 to (count of msgs)
\(mailCriteriaMatch)
			if ok then
				if flagVal is "1" then
					set flagged status of (item i of msgs) to true
					if colorIdx is not "" then set flag index of (item i of msgs) to (colorIdx as integer)
				else
					set flagged status of (item i of msgs) to false
				end if
				set n to n + 1
			end if
		end repeat
		if flagVal is "1" then
			return "OK flagged " & n & " message(s)"
		else
			return "OK unflagged " & n & " message(s)"
		end if
	end tell
end run

\(parseISOHandler)
"""

// mail.junk, set/clear junk mail status on matched messages (single pass, same
// rationale as flag). argv: account, mailbox, <criteria 3-13>, junk(14: "1"/"0").
private let junkScript = """
on run argv
	set acctName to item 1 of argv
	set mbName to item 2 of argv
\(mailCriteriaParse)
	set junkVal to item 14 of argv
	tell application "Mail"
\(resolveMailbox)
\(mailCriteriaFetch)
		set n to 0
		repeat with i from 1 to (count of msgs)
\(mailCriteriaMatch)
			if ok then
				set junk mail status of (item i of msgs) to (junkVal is "1")
				set n to n + 1
			end if
		end repeat
		if junkVal is "1" then
			return "OK marked " & n & " message(s) as junk"
		else
			return "OK unmarked " & n & " message(s)"
		end if
	end tell
end run

\(parseISOHandler)
"""

// Read-only counter for the approval preview. Returns "count|kilobytes"
// (integers only, see formatImpact).
private let countScript = """
on run argv
	set acctName to item 1 of argv
	set mbName to item 2 of argv
\(mailCriteriaParse)
	tell application "Mail"
\(resolveMailbox)
\(mailCriteriaFetch)
		set c to 0
		set tot to 0.0
		repeat with i from 1 to (count of msgs)
\(mailCriteriaMatch)
			if ok then
				set c to c + 1
				set tot to tot + (item i of theSizes)
			end if
		end repeat
		return (c as string) & "|" & (((tot / 1024) as integer) as string)
	end tell
end run

\(parseISOHandler)
"""

// Read-only: RFC Message-IDs (one per line) of messages matching the criteria.
// The input the Gmail IMAP archive path needs to target each message on the
// server. `message id` is the bare id (no angle brackets), which is how Gmail's
// `UID SEARCH HEADER MESSAGE-ID` resolves it (see IMAPClient).
private let messageIDsScript = """
on run argv
	set acctName to item 1 of argv
	set mbName to item 2 of argv
\(mailCriteriaParse)
	tell application "Mail"
\(resolveMailbox)
\(mailCriteriaFetch)
		set acc to {}
		repeat with i from 1 to (count of msgs)
\(mailCriteriaMatch)
			if ok then set end of acc to (message id of (item i of msgs))
		end repeat
		set AppleScript's text item delimiters to linefeed
		return acc as string
	end tell
end run

\(parseISOHandler)
"""

private let calScript = """
on run argv
	set calName to item 1 of argv
	set theSummary to item 2 of argv
	set dDays to (item 3 of argv) as integer
	set hourStr to (item 4 of argv)
	set durMin to (item 5 of argv) as integer
	set locStr to item 6 of argv
	set noteStr to item 7 of argv
	set urlStr to item 8 of argv
	tell application "Calendar"
		set startDate to ((current date) + (dDays * days))
		if hourStr is not "" then
			set hours of startDate to (hourStr as integer)
			set minutes of startDate to 0
			set seconds of startDate to 0
		end if
		set endDate to (startDate + (durMin * minutes))
		tell calendar calName
			set ev to (make new event with properties {summary:theSummary, start date:startDate, end date:endDate})
			if locStr is not "" then set location of ev to locStr
			if noteStr is not "" then set description of ev to noteStr
			if urlStr is not "" then set url of ev to urlStr
			return "OK event @ " & ((start date of ev) as string)
		end tell
	end tell
end run
"""

// reminder.lists / reminder.find are native now (EventKit, see RemindersService)
// AppleScript only saw top-level lists, EventKit sees grouped lists too.

// reminder.add is native now (EventKit, see RemindersService.add), AppleScript
// hung on an AppleEvent timeout (-1712) under launchd and only saw top-level lists.

// reminder.addList, argv: name(1). Create a list only if none with that name
// exists (Reminders allows duplicate list names, so guard to stay idempotent).
private let reminderAddListScript = """
on run argv
	set listName to item 1 of argv
	tell application "Reminders"
		if (count of (lists whose name is listName)) > 0 then
			return "OK list exists: " & listName
		end if
		make new list with properties {name:listName}
		return "OK list created: " & listName
	end tell
end run
"""

// reminder.renameList, argv: from(1), to(2). Rename the first list named `from`.
private let reminderRenameListScript = """
on run argv
	set oldName to item 1 of argv
	set newName to item 2 of argv
	tell application "Reminders"
		if (count of (lists whose name is oldName)) is 0 then return "(no list named " & oldName & ")"
		set name of (first list whose name is oldName) to newName
		return "OK list renamed: " & oldName & " -> " & newName
	end tell
end run
"""

// reminder.deleteList / reminder.clearCompleted are native now (EventKit, see
// RemindersService), so they reach grouped lists AppleScript can't, and the
// approval-card previews call RemindersService.{listCount,completedCount}.

// reminder.complete, set completed on reminders whose name contains nameQ.
// argv: list(1, "" = all), name(2), done(3: "1"/"0").
private let reminderCompleteScript = """
on run argv
	set listQ to item 1 of argv
	set nameQ to item 2 of argv
	set doneVal to item 3 of argv
	tell application "Reminders"
		if listQ is "" then
			set theLists to lists
		else
			set theLists to {(first list whose name is listQ)}
		end if
		set n to 0
		repeat with theList in theLists
			repeat with theRem in (reminders of theList)
				if (name of theRem) contains nameQ then
					set completed of theRem to (doneVal is "1")
					set n to n + 1
				end if
			end repeat
		end repeat
		return "OK updated " & n & " reminder(s)"
	end tell
end run
"""

// reminder.delete, delete reminders whose name contains nameQ. argv: list(1,
// "" = all), name(2). Collect first, then delete (deleting mutates the list).
// Same fix as note.delete: refs are resolved with `contents of theRem` to stable
// `reminder id` specifiers (the raw loop var is positional and no longer resolves
// at delete time), and a failed delete is raised, never swallowed, so the audit
// can't record a silent "OK deleted 0".
private let reminderDeleteScript = """
on run argv
	set listQ to item 1 of argv
	set nameQ to item 2 of argv
	tell application "Reminders"
		if listQ is "" then
			set theLists to lists
		else
			set theLists to {(first list whose name is listQ)}
		end if
		set victims to {}
		repeat with theList in theLists
			repeat with theRem in (reminders of theList)
				if (name of theRem) contains nameQ then set end of victims to (contents of theRem)
			end repeat
		end repeat
		set n to 0
		set lastErr to ""
		repeat with v in victims
			try
				delete v
				set n to n + 1
			on error e
				set lastErr to e
			end try
		end repeat
		if n < (count of victims) then error "deleted " & n & " of " & (count of victims) & " reminder(s); last error: " & lastErr
		return "OK deleted " & n & " reminder(s)"
	end tell
end run
"""

// Localized names of the Notes "Recently Deleted" folder. The note matchers
// iterate accounts→folders→notes (NOT the flat `notes`, which silently folds in
// trashed notes) and skip these folders, so an already-deleted note never
// resurfaces in find/open and note.delete can't re-match (and thus PERMANENTLY
// purge) a note that's already in the trash. Appended to each matcher script as a
// top-level handler; called via `my isTrashFolder(...)` from inside the Notes tell.
private let trashFolderHandler = """
on isTrashFolder(folderName)
	set trashNames to {"Recently Deleted", "Supprimées récemment", "Suppressions récentes", "Eliminadas recientemente", "Zuletzt gelöscht", "Eliminati di recente", "Eliminate di recente", "Onlangs verwijderd", "Recentemente eliminadas", "Apagados recentemente"}
	ignoring case
		repeat with t in trashNames
			if folderName is (t as string) then return true
		end repeat
	end ignoring
	return false
end isTrashFolder
"""

private let noteScript = """
on run argv
	tell application "Notes"
		set n to (make new note with properties {body:("<div><b>" & (item 1 of argv) & "</b></div><div>" & (item 2 of argv) & "</div>")})
		return "OK note: " & (name of n)
	end tell
end run
"""

// note.open, argv: name(1). Activate Notes and show the first LIVE note whose
// name contains the query (trash folders skipped). UI-only side effect -> .read.
private let noteOpenScript = """
on run argv
	set q to item 1 of argv
	tell application "Notes"
		activate
		repeat with theAcc in accounts
			repeat with f in folders of theAcc
				if my isTrashFolder(name of f) is false then
					repeat with n in notes of f
						if (name of n) contains q then
							show n
							return "OK opened: " & (name of n)
						end if
					end repeat
				end if
			end repeat
		end repeat
		return "(no matching note)"
	end tell
end run

\(trashFolderHandler)
"""

// note.update, argv: name(1, locator substring), append(2, HTML or ""),
// body(3, HTML or ""). Refuses on 0 or >1 match. `name` (first line) is read-only
// in Notes, so a body REPLACE re-bolds the current title and keeps it on top.
private let noteUpdateScript = """
on run argv
	set q to item 1 of argv
	set appendHTML to item 2 of argv
	set bodyHTML to item 3 of argv
	tell application "Notes"
		set matches to {}
		repeat with theAcc in accounts
			repeat with f in folders of theAcc
				if my isTrashFolder(name of f) is false then
					repeat with n in notes of f
						if (name of n) contains q then set end of matches to (contents of n)
					end repeat
				end if
			end repeat
		end repeat
		if (count of matches) is 0 then return "(no matching note)"
		if (count of matches) > 1 then return "(ambiguous: " & (count of matches) & " notes match; make name= more specific)"
		set theNote to item 1 of matches
		if bodyHTML is not "" then
			set body of theNote to ("<div><b>" & (name of theNote) & "</b></div><div>" & bodyHTML & "</div>")
		end if
		if appendHTML is not "" then
			set body of theNote to ((body of theNote) & "<div>" & appendHTML & "</div>")
		end if
		return "OK updated: " & (name of theNote)
	end tell
end run

\(trashFolderHandler)
"""

// note.delete, argv: name(1, substring). Move every matching LIVE note to
// Recently Deleted (trash folders skipped, so we never re-delete = permanently
// purge an already-trashed note). Collect refs first, then delete. Refs are
// resolved with `contents of n` to stable `note id "x-coredata..."` specifiers:
// the raw loop var is a positional `item k of every note of item j of every
// folder ...` that Notes fails to resolve at delete time (-1728). A failed delete
// is raised, never swallowed, so the audit can't record a silent "OK deleted 0".
// Paired with noteMatchNamesScript for the approval-card preview.
private let noteDeleteScript = """
on run argv
	set q to item 1 of argv
	tell application "Notes"
		set victims to {}
		repeat with theAcc in accounts
			repeat with f in folders of theAcc
				if my isTrashFolder(name of f) is false then
					repeat with n in notes of f
						if (name of n) contains q then set end of victims to (contents of n)
					end repeat
				end if
			end repeat
		end repeat
		set ndel to 0
		set lastErr to ""
		repeat with v in victims
			try
				delete v
				set ndel to ndel + 1
			on error e
				set lastErr to e
			end try
		end repeat
		if ndel < (count of victims) then error "deleted " & ndel & " of " & (count of victims) & " note(s); last error: " & lastErr
		return "OK deleted " & ndel & " note(s)"
	end tell
end run

\(trashFolderHandler)
"""

// Read-only: names of LIVE notes whose name contains the query, one per line
// (trash skipped, matching note.delete). Feeds note.delete's preview so the human
// sees exactly what will be deleted.
private let noteMatchNamesScript = """
on run argv
	set q to item 1 of argv
	tell application "Notes"
		set acc to {}
		repeat with theAcc in accounts
			repeat with f in folders of theAcc
				if my isTrashFolder(name of f) is false then
					repeat with n in notes of f
						if (name of n) contains q then set end of acc to (name of n)
					end repeat
				end if
			end repeat
		end repeat
		set AppleScript's text item delimiters to linefeed
		return acc as string
	end tell
end run

\(trashFolderHandler)
"""

// note.list, folders + note count (discovery, mirrors reminder.lists).
private let noteListScript = """
on run argv
	tell application "Notes"
		set out to ""
		repeat with f in folders
			set out to out & (name of f) & " (" & (count of notes of f) & ")" & linefeed
		end repeat
		return out
	end tell
end run
"""

// note.find, argv: name(1), body(2), limit(3). One line: folder || name ||
// modified. Iterates per-folder (trash skipped), which ALSO fixes the folder
// column: the flat `notes` traversal couldn't resolve `name of container`, so it
// always printed blank, `name of f` here is the real folder.
private let noteFindScript = """
on run argv
	set nameQ to item 1 of argv
	set bodyQ to item 2 of argv
	set lim to (item 3 of argv) as integer
	tell application "Notes"
		set acc to {}
		repeat with theAcc in accounts
			repeat with f in folders of theAcc
				if my isTrashFolder(name of f) is false then
					repeat with n in notes of f
						set ok to true
						if nameQ is not "" and ((name of n) does not contain nameQ) then set ok to false
						if ok and bodyQ is not "" and ((plaintext of n) does not contain bodyQ) then set ok to false
						if ok then set end of acc to (name of f) & " || " & (name of n) & " || " & ((modification date of n) as string)
					end repeat
				end if
			end repeat
		end repeat
		if lim > 0 and (count of acc) > lim then set acc to items 1 thru lim of acc
		set AppleScript's text item delimiters to linefeed
		return acc as string
	end tell
end run

\(trashFolderHandler)
"""

// note.read, argv: name(1, locator substring). Return the plaintext body of the
// SINGLE matching LIVE note (trash skipped). Refuses on 0 or >1 match, mirroring
// note.update, so a vague filter can't silently read the wrong note.
private let noteReadScript = """
on run argv
	set q to item 1 of argv
	tell application "Notes"
		set matches to {}
		repeat with theAcc in accounts
			repeat with f in folders of theAcc
				if my isTrashFolder(name of f) is false then
					repeat with n in notes of f
						if (name of n) contains q then set end of matches to (contents of n)
					end repeat
				end if
			end repeat
		end repeat
		if (count of matches) is 0 then return "(no matching note)"
		if (count of matches) > 1 then return "(ambiguous: " & (count of matches) & " notes match; make name= more specific)"
		set theNote to item 1 of matches
		return (name of theNote) & linefeed & "----" & linefeed & (plaintext of theNote)
	end tell
end run

\(trashFolderHandler)
"""

// contact.find, argv: query(1, name substring), email(2, email substring),
// limit(3). One line: name || org || emails || phones.
private let contactFindScript = """
on run argv
	set qName to item 1 of argv
	set qEmail to item 2 of argv
	set lim to (item 3 of argv) as integer
	tell application "Contacts"
		if qName is not "" then
			set cand to (people whose name contains qName)
		else
			set cand to people
		end if
		set acc to {}
		repeat with p in cand
			set ok to true
			if qEmail is not "" then
				set ok to false
				repeat with e in emails of p
					if (value of e) contains qEmail then set ok to true
				end repeat
			end if
			if ok then
				set em to ""
				repeat with e in emails of p
					set em to em & (value of e) & " "
				end repeat
				set ph to ""
				repeat with t in phones of p
					set ph to ph & (value of t) & " "
				end repeat
				set org to (organization of p)
				if org is missing value then set org to ""
				set end of acc to (name of p) & " || " & org & " || " & em & "|| " & ph
				if lim > 0 and (count of acc) ≥ lim then exit repeat
			end if
		end repeat
		set AppleScript's text item delimiters to linefeed
		return acc as string
	end tell
end run
"""

// contact.add, argv: first(1), last(2), name(3, used if first+last empty),
// email(4), phone(5), org(6). `save` persists the new card.
private let contactAddScript = """
on run argv
	set fn to item 1 of argv
	set ln to item 2 of argv
	set fullN to item 3 of argv
	set em to item 4 of argv
	set ph to item 5 of argv
	set org to item 6 of argv
	tell application "Contacts"
		set p to make new person
		if fn is not "" then set first name of p to fn
		if ln is not "" then set last name of p to ln
		if fn is "" and ln is "" and fullN is not "" then set first name of p to fullN
		if org is not "" then set organization of p to org
		if em is not "" then make new email at end of emails of p with properties {label:"work", value:em}
		if ph is not "" then make new phone at end of phones of p with properties {label:"mobile", value:ph}
		save
		return "OK contact created: " & (name of p)
	end tell
end run
"""

// imessage.send, argv: to(1, phone/email), text(2). Messages scripting is
// version-sensitive; `participant ... of <iMessage account>` may need adjusting.
private let imessageScript = """
on run argv
	set toAddr to item 1 of argv
	set theText to item 2 of argv
	tell application "Messages"
		set svc to (1st account whose service type is iMessage)
		send theText to participant toAddr of svc
	end tell
	return "OK imessage sent to " & toAddr
end run
"""

// finder.reveal, argv: path(1, POSIX). Reveals the item + brings Finder forward.
private let finderRevealScript = """
on run argv
	set p to item 1 of argv
	tell application "Finder"
		reveal (POSIX file p as alias)
		activate
	end tell
	return "OK revealed " & p
end run
"""

// app.quit, the apps the harness is allowed to quit. Enforced in Swift
// (appQuit.build) so app.quit can never be turned on arbitrary / system apps.
private let quittableApps = ["Mail", "Contacts", "Calendar", "Notes", "Messages", "Reminders"]

// app.quit, quit gracefully, but ONLY if the app is actually running (System
// Events check) so we never launch-just-to-quit. `quit` lets the app save / prompt
// on unsaved work; it's reversible (relaunches on next harness use).
private let appQuitScript = """
on run argv
	set appName to item 1 of argv
	tell application "System Events"
		set isRunning to (exists (application process appName))
	end tell
	if not isRunning then return "(not running: " & appName & ")"
	tell application appName to quit
	return "OK quit: " & appName
end run
"""
