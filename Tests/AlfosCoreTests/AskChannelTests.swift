import XCTest
@testable import AlfosCore

/// The channel factory (the user-or-LLM choice) and the mail reply-parsing, the
/// transport layer of the ask/answer loop. The mail parsing is the bit that runs
/// against live Mail.app and is otherwise unexercised, so it's pinned here against
/// synthetic `mail.search` output.
final class AskChannelTests: XCTestCase {

    // MARK: - Factory (AskChannels)

    func testFactoryResolvesByIdWithFallback() {
        XCTAssertEqual(AskChannels.make("mail").id, "mail")
        XCTAssertEqual(AskChannels.make("cockpit").id, "cockpit")
        // iMessage is temporarily out of the factory (chat.db round-trip broken):
        // an unknown id falls back to the default rather than crashing.
        XCTAssertEqual(AskChannels.make("message").id, AskChannels.defaultId, "message disabled → default")
        XCTAssertEqual(AskChannels.make(nil).id, AskChannels.defaultId, "nil → default")
        XCTAssertEqual(AskChannels.make("bogus").id, AskChannels.defaultId, "unknown → default, never crash")
    }

    func testFactoryIdsAndHarvestFlags() {
        // "message" temporarily removed, restore to ["mail", "message", "cockpit"]
        // once the iMessage harvest is fixed (see AskChannel.swift).
        XCTAssertEqual(AskChannels.ids, ["mail", "cockpit"])
        XCTAssertTrue(AskChannels.make("mail").needsHarvest, "async channels are polled")
        XCTAssertFalse(AskChannels.make("cockpit").needsHarvest, "cockpit answers are pushed by the UI")
    }

    func testCorrelationTagFormat() {
        let q = FeedbackItem(id: "a8492af2", kind: .question, text: "?")
        XCTAssertEqual(AskChannels.make("mail").tag(q), "[alfos#a8492af2]")
    }

    /// The cockpit channel never sends anything, the row is the delivery.
    func testCockpitDeliverIsNoSend() throws {
        let handle = try CockpitAskChannel().deliver(FeedbackItem(kind: .question, text: "?"))
        XCTAssertNil(handle)
    }

    // MARK: - Mail reply parsing (replyHit)

    /// `mail.search` line shape: `acct/box || date || size || from || subject`.
    private func line(_ box: String, _ from: String, _ subject: String) -> String {
        "\(box) || 2026-06-16 || 2 KB || \(from) || \(subject)"
    }

    func testReplyHitPicksTheReplyNotTheOriginal() {
        let mail = MailAskChannel()
        let out = [
            line("me/INBOX", "me@x.com", "[alfos#a1] archive 40 mails?"),       // original self-mail
            line("me/INBOX", "me@x.com", "Re: [alfos#a1] archive 40 mails?"),   // the reply
        ].joined(separator: "\n")
        let hit = mail.replyHit(out)
        XCTAssertEqual(hit?.account, "me")
        XCTAssertEqual(hit?.mailbox, "INBOX")
    }

    func testReplyHitNilWhenNoReplyYet() {
        let mail = MailAskChannel()
        let out = line("me/INBOX", "me@x.com", "[alfos#a1] archive 40 mails?")   // only the original
        XCTAssertNil(mail.replyHit(out), "no Re: → nothing to harvest, don't echo the question")
    }

    func testReplyHitHandlesGmailNestedMailbox() {
        let mail = MailAskChannel()
        // Gmail mailbox names contain "/", so column 1 splits on the FIRST "/" only.
        let out = line("me/[Gmail]/All Mail", "me@x.com", "RE: [alfos#a1] ok?")
        let hit = mail.replyHit(out)
        XCTAssertEqual(hit?.account, "me")
        XCTAssertEqual(hit?.mailbox, "[Gmail]/All Mail")
    }

    // MARK: - Cleanup target parsing (inboxAccounts)

    func testInboxAccountsDistinctAndOrdered() {
        let mail = MailAskChannel()
        let out = [
            line("Perso/INBOX", "me@x.com", "[alfos#a1] q?"),
            line("Perso/INBOX", "me@x.com", "Re: [alfos#a1] q?"),   // same account → de-duped
            line("Work/INBOX", "me@x.com", "[alfos#a1] q?"),
        ].joined(separator: "\n")
        XCTAssertEqual(mail.inboxAccounts(out), ["Perso", "Work"])
    }

    func testInboxAccountsEmptyOnNoHits() {
        XCTAssertTrue(MailAskChannel().inboxAccounts("").isEmpty)
    }
}
