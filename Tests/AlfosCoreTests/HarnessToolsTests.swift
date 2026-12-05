import XCTest
@testable import AlfosCore

/// `validatedNotifyBody` is the pure guard `mail.notify` runs before sending
/// (a blank mail.notify body must fail, not succeed), kept HarnessConfig-free (no owner email needed) so it's testable
/// without touching the real config.json.
final class HarnessToolsTests: XCTestCase {

    func testEmptyBodyRejected() {
        XCTAssertThrowsError(try validatedNotifyBody("")) { error in
            guard case ToolError.badArg = error else { return XCTFail("expected badArg, got \(error)") }
        }
    }

    func testWhitespaceOnlyBodyRejected() {
        XCTAssertThrowsError(try validatedNotifyBody("   \n\t  ")) { error in
            guard case ToolError.badArg = error else { return XCTFail("expected badArg, got \(error)") }
        }
    }

    func testNonEmptyBodyPassesThrough() throws {
        XCTAssertEqual(try validatedNotifyBody("today's digest: ..."), "today's digest: ...")
    }

    // Sender targeting: mail.body/open/reply/... accept a `from=` selector alone (subject
    // unknown), reject a no-selector or whitespace-only call, and trim the
    // selector values before they reach the AppleScript matcher.

    func testMailBodyFromOnlySelectorPasses() throws {
        let built = try Tools.mailBody.build(["account": "iCloud", "mailbox": "INBOX", "from": "boss@co"])
        XCTAssertEqual(built.argv[4], "boss@co")   // from at argv item 5
        XCTAssertEqual(built.argv[5], "")          // messageId slot empty
    }

    func testMailBodyNoSelectorRejected() {
        XCTAssertThrowsError(try Tools.mailBody.build(["account": "iCloud", "mailbox": "INBOX"])) { error in
            guard case ToolError.missingArg = error else { return XCTFail("expected missingArg, got \(error)") }
        }
    }

    func testMailBodyWhitespaceOnlySubjectContainsRejected() {
        XCTAssertThrowsError(try Tools.mailBody.build(
            ["account": "iCloud", "mailbox": "INBOX", "subjectContains": "   "])) { error in
            guard case ToolError.missingArg = error else { return XCTFail("expected missingArg, got \(error)") }
        }
    }

    func testMailReplyFromOnlySelectorTrimmed() throws {
        let built = try Tools.mailReply.build(
            ["account": "iCloud", "mailbox": "INBOX", "from": "  boss@co  ", "body": "ok"])
        XCTAssertTrue(built.argv.contains("boss@co"))       // trimmed
        XCTAssertFalse(built.argv.contains("  boss@co  "))  // raw value never reaches the script
    }

    // messageId= pins one exact message, for a recurring-subject thread: it's a valid selector on its own
    // and lands at argv position 6, shifting reply's body/flag to 7/8.

    func testMailBodyMessageIdOnlySelectorPasses() throws {
        let built = try Tools.mailBody.build(["account": "iCloud", "mailbox": "INBOX", "messageId": "abc@ex.com"])
        XCTAssertEqual(built.argv.count, 6)
        XCTAssertEqual(built.argv[5], "abc@ex.com")   // midQ at argv item 6
        XCTAssertEqual(built.argv[2], "")             // no subject
    }

    func testMailReplyMessageIdShiftsBodyAndFlag() throws {
        let built = try Tools.mailReply.build(
            ["account": "iCloud", "mailbox": "INBOX", "messageId": " abc@ex.com ", "body": "hi"])
        XCTAssertEqual(built.argv[5], "abc@ex.com")   // trimmed messageId at item 6
        XCTAssertEqual(built.argv[6], "hi")           // body shifted to item 7
        XCTAssertEqual(built.argv[7], "0")            // replyAll flag at item 8
    }

    // Empty MCP initialize.instructions is fixed: the handshake seeds a non-empty, em-dash-free hint.
    func testMcpInstructionsSeeded() {
        XCTAssertFalse(AlfosGuides.mcpInstructions.isEmpty)
        XCTAssertTrue(AlfosGuides.mcpInstructions.contains("how_it_works"))
        XCTAssertFalse(AlfosGuides.mcpInstructions.contains("\u{2014}"))  // em dash
        XCTAssertFalse(AlfosGuides.mcpInstructions.contains("\u{2013}"))  // en dash
    }
}
