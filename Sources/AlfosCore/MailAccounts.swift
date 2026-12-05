import Foundation

/// Reads Mail.app's configured accounts (display name + login + IMAP server) via a
/// single osascript. Two jobs:
///  1. AUTO-DETECT Gmail accounts so the harness can route their archiving over
///     IMAP, a scripted Mail.app move can never drop Gmail's `\Inbox` label, so a
///     Gmail account MUST archive over IMAP even without a manual config entry
///     (see `MailArchiveService.resolveIMAP`).
///  2. Let Settings → Archive surface WHICH Gmail accounts still need an app
///     password, so setup isn't a guessing game.
///
/// Non-secret: only names/emails/servers are read here, the app password itself
/// always lives in the Keychain (see `Keychain`).
public enum MailAccounts {
    public struct Info: Sendable, Equatable, Identifiable {
        /// Mail.app account display name (e.g. "FAMILY"), the handle
        /// the osascript tools target accounts by.
        public let mailAccountName: String
        /// First email address Mail.app lists for the account (the IMAP login /
        /// Keychain key).
        public let email: String
        /// IMAP server host as Mail.app reports it (e.g. "imap.gmail.com").
        public let server: String

        public var id: String { mailAccountName }

        /// Gmail / Google Workspace: the server is Google's IMAP, or it's a plain
        /// `@gmail.com` address. (Workspace custom domains keep `imap.gmail.com`.)
        public var isGmail: Bool {
            let s = server.lowercased()
            return s.contains("imap.gmail.com") || s.contains("googlemail")
                || email.lowercased().hasSuffix("@gmail.com")
        }

        public init(mailAccountName: String, email: String, server: String) {
            self.mailAccountName = mailAccountName
            self.email = email
            self.server = server
        }
    }

    /// Every Mail.app account as (name, first email, server). Empty when Mail can't
    /// be queried (not installed / Automation not granted). Each field is wrapped in
    /// a `try` so one odd account (e.g. Exchange with no server name) can't abort
    /// the whole list. Tab-separated, one line per account.
    public static func all() -> [Info] {
        let script = """
        tell application "Mail"
            set out to ""
            repeat with a in accounts
                set nm to (name of a) as text
                set sv to ""
                try
                    set sv to (server name of a) as text
                end try
                set em to ""
                try
                    set addrs to email addresses of a
                    if (count of addrs) > 0 then set em to (item 1 of addrs) as text
                end try
                set out to out & nm & tab & em & tab & sv & linefeed
            end repeat
            return out
        end tell
        """
        let r = OSAScript.run(script)
        guard r.ok else { return [] }
        return r.output.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard f.count == 3, !f[0].isEmpty else { return nil }
            return Info(mailAccountName: f[0],
                        email: f[1].trimmingCharacters(in: .whitespacesAndNewlines),
                        server: f[2].trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// Just the Gmail / Google Workspace accounts, the ones that must archive over
    /// IMAP and therefore need an app password.
    public static func gmail() -> [Info] { all().filter(\.isGmail) }
}
