import XCTest
@testable import AlfosCore

/// `mail.thread` (the one-call thread summary): the AppleScript emits `total=<M>` + unsorted
/// `<iso> || <from> || <id> || <snippet>` lines; `MailThread.format` must sort
/// chronologically, dedupe participants, and survive `||` inside a snippet.
final class MailThreadTests: XCTestCase {

    func testFormatSortsChronologicallyAndDedupesParticipants() {
        let raw = """
        total=3
        2026-06-24 16:10 || Alice <alice@example.com> || id3@example.com || logistics wrap-up
        2026-06-24 14:51 || Alice <alice@example.com> || id1@example.com || first, scope of the report
        2026-06-24 15:28 || Bob <bob@example.com> || id2@example.com || re: destructive polls
        """
        let out = MailThread.format(raw)

        // Oldest first: id1 (14:51) before id2 (15:28) before id3 (16:10).
        let p1 = out.range(of: "id1@example.com")!.lowerBound
        let p2 = out.range(of: "id2@example.com")!.lowerBound
        let p3 = out.range(of: "id3@example.com")!.lowerBound
        XCTAssertTrue(p1 < p2 && p2 < p3, "messages must be oldest-first")

        XCTAssertTrue(out.contains("3 message(s)"))
        XCTAssertTrue(out.contains("participants: Alice, Bob"), "deduped, first-seen order; got: \(out)")
    }

    func testFormatEmptyThread() {
        XCTAssertEqual(MailThread.format("total=0"), "(no messages in that thread)")
    }

    func testFormatSnippetWithEmbeddedPipes() {
        let raw = "total=1\n2026-01-01 09:00 || A <a@x> || i@x || a || b || c"
        let out = MailThread.format(raw)
        XCTAssertTrue(out.contains("a || b || c"), "a || inside the body must not split the snippet")
    }

    func testFormatNotesTruncationWhenCapped() {
        let raw = "total=9\n2026-01-01 09:00 || A <a@x> || i@x || only one shown"
        XCTAssertTrue(MailThread.format(raw).contains("showing oldest-first 1"))
    }

    func testToolRequiresSubjectSelector() {
        XCTAssertThrowsError(try Tools.mailThread.build(["account": "iCloud", "mailbox": "INBOX"])) { error in
            guard case ToolError.missingArg = error else { return XCTFail("expected missingArg, got \(error)") }
        }
    }

    func testToolBuildArgvPositions() throws {
        let built = try Tools.mailThread.build(
            ["account": "iCloud", "mailbox": "INBOX", "subjectContains": "Report"])
        XCTAssertEqual(built.argv, ["iCloud", "INBOX", "", "Report", "", "20"])
    }
}
