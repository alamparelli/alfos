import Foundation

/// Archiving mail for the harness. "Archive" means: take the message out of the
/// mailbox (INBOX) while keeping it in the account, never Trash.
///
/// Gmail can't be archived through Mail.app's AppleScript layer: a scripted
/// move/delete never removes the `\Inbox` label server-side (empirically
/// verified). So for accounts the user opted into IMAP archiving
/// (`HarnessConfig.imapAccounts`), this removes the message from INBOX directly
/// on the server over IMAP (see `IMAPClient`). Every OTHER account archives the
/// ordinary way: an AppleScript move into the account's "Archive" mailbox,
/// reusing the existing `mail.move` script (one move implementation, not two).
///
/// The routing is TRANSPARENT to the caller: an agent always issues
/// `mail.archive account=… <criteria>`; whether it travels over IMAP or through
/// Mail is decided HERE, from config. Synchronous on purpose, it slots into the
/// blocking harness execution model (`Tool.nativeRun`) exactly like
/// `OSAScript.run` and `CalendarService`, and runs unchanged whether the CLI
/// enqueues it or the cockpit executes it on approval.
public enum MailArchiveService {
    /// Mailbox non-Gmail accounts archive into (the standard IMAP special-use folder).
    public static let fallbackArchiveMailbox = "Archive"

    public enum ArchiveError: Error, CustomStringConvertible {
        case missingCredential(String)
        case osascript(String)
        case imap(String)
        public var description: String {
            switch self {
            case .missingCredential(let email):
                return "no app password in Keychain for \(email) - add it in Settings → Archive."
            case .osascript(let m): return "could not read the messages to archive: \(m)"
            case .imap(let m):      return "IMAP archive failed: \(m)"
            }
        }
    }

    /// The IMAP archive account the user explicitly opted in (Settings → Archive).
    /// `nil` ⇒ no manual entry for this account.
    private static func imapAccount(_ account: String) -> IMAPArchiveAccount? {
        HarnessConfig.load().imapAccounts.first { $0.mailAccountName == account }
    }

    /// How `account` should archive. An explicit opt-in entry wins; otherwise we
    /// auto-detect Gmail from Mail.app itself, because a scripted Mail.app move
    /// can NEVER drop Gmail's `\Inbox` label (empirically verified), a Gmail
    /// account therefore MUST archive over IMAP even when the user never added it
    /// to `imapAccounts`. `nil` ⇒ archive via a Mail.app move into "Archive".
    ///
    /// The email/host come from Mail.app's own account config; the app password is
    /// still read from the Keychain (keyed by that email), so a Gmail account the
    /// user hasn't set a password for fails with a clear "add it in Settings →
    /// Archive" error instead of a cryptic "Archive mailbox not found (-2700)".
    private static func resolveIMAP(_ account: String) -> IMAPArchiveAccount? {
        imapAccount(account) ?? gmailAccountFromMail(account)
    }

    /// Human-readable archive destination for the approval preview, so the card
    /// shows WHERE the mail will go before the human approves.
    public static func destinationLabel(account: String) -> String {
        resolveIMAP(account) != nil ? "archive (IMAP \\Inbox)" : fallbackArchiveMailbox
    }

    /// Archive every message in `args["mailbox"]` (default INBOX) matching the
    /// shared criteria. Routes to IMAP or a Mail.app move, transparently.
    public static func archive(args: [String: String]) throws -> String {
        let account = args["account"] ?? ""
        let mailbox = args["mailbox"] ?? "INBOX"
        if let imap = resolveIMAP(account) {
            return try archiveOverIMAP(account: account, mailbox: mailbox, criteria: args, imap: imap)
        }
        return try archiveByMove(args: args, mailbox: mailbox)
    }

    // MARK: Gmail auto-detection

    /// Look `account` up in Mail.app's own account list and return an
    /// `IMAPArchiveAccount` ONLY when it's Gmail / Google Workspace, so the caller
    /// can route it over IMAP with no manual config. `nil` for non-Gmail accounts
    /// (or if Mail.app can't be queried), which then archive via a normal move.
    /// Reuses `MailAccounts` so there is ONE osascript / Gmail-detection impl.
    private static func gmailAccountFromMail(_ account: String) -> IMAPArchiveAccount? {
        guard !account.isEmpty,
              let info = MailAccounts.all().first(where: { $0.mailAccountName == account && $0.isGmail }),
              !info.email.isEmpty else { return nil }
        return IMAPArchiveAccount(mailAccountName: account, email: info.email, host: "imap.gmail.com")
    }

    // MARK: Gmail / IMAP

    /// Resolve the matching INBOX messages to their RFC Message-IDs (via the
    /// shared osascript matcher), then drop `\Inbox` for each over IMAP.
    private static func archiveOverIMAP(account: String, mailbox: String,
                                        criteria: [String: String], imap: IMAPArchiveAccount) throws -> String {
        guard let password = Keychain.password(account: imap.email) else {
            throw ArchiveError.missingCredential(imap.email)
        }
        let match = mailMatchingMessageIDs(account: account, mailbox: mailbox, criteria: criteria)
        guard match.ok else { throw ArchiveError.osascript(match.error) }
        guard !match.ids.isEmpty else { return "OK archived 0 message(s) - no match" }
        do {
            let n = try IMAPClient.archiveByMessageID(
                host: imap.host, port: UInt16(imap.port),
                email: imap.email, password: password, messageIDs: match.ids)
            return "OK archived \(n) message(s) - moved out of INBOX over IMAP"
        } catch {
            throw ArchiveError.imap("\(error)")
        }
    }

    // MARK: Other providers, Mail.app move

    /// Non-Gmail accounts archive the normal way: move matched messages into the
    /// account's "Archive" mailbox. Routes through `mail.move` AND the shared
    /// `HarnessRunner.executeBuilt` path, so there is ONE move implementation and
    /// ONE execution path, neither can drift from `mail.move`'s behaviour.
    private static func archiveByMove(args: [String: String], mailbox: String) throws -> String {
        var moveArgs = args
        moveArgs["mailbox"] = mailbox
        moveArgs["dest"] = (args["dest"]?.isEmpty == false) ? args["dest"]! : fallbackArchiveMailbox
        let r = HarnessRunner.executeBuilt(Tools.mailMove, args: moveArgs)
        guard r.ok else { throw ArchiveError.osascript(r.error) }
        return r.output   // "OK moved N message(s) -> Archive"
    }
}
