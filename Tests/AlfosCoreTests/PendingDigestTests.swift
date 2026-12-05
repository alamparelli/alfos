import XCTest
import Foundation
@testable import AlfosCore

/// Approval integrity: a queued entry must still match the digest recorded the
/// first time the cockpit saw it.
final class PendingDigestTests: XCTestCase {
    private let args = ["account": "iCloud", "mailbox": "INBOX", "query": "newsletter"]

    func testDigestIsDeterministicAndOrderIndependent() {
        let a = PendingDigest.digest(of: args)
        XCTAssertEqual(a, PendingDigest.digest(of: args))
        let reordered: [String: String] = ["query": "newsletter", "mailbox": "INBOX", "account": "iCloud"]
        XCTAssertEqual(a, PendingDigest.digest(of: reordered))
        XCTAssertEqual(a.count, 64)
    }

    func testDifferentValueGivesDifferentDigest() {
        var changed = args
        changed["query"] = "invoice"
        XCTAssertNotEqual(PendingDigest.digest(of: args), PendingDigest.digest(of: changed))
        var extra = args
        extra["extra"] = "x"
        XCTAssertNotEqual(PendingDigest.digest(of: args), PendingDigest.digest(of: extra))
    }

    func testRecordIfAbsentKeepsFirstDigest() throws {
        let db = try AlfosDB.inMemory().pendingDigests
        db.recordIfAbsent(id: "p1", tool: "mail.delete", digest: "first")
        db.recordIfAbsent(id: "p1", tool: "mail.delete", digest: "second")
        XCTAssertEqual(db.digest(for: "p1"), "first")
        db.remove(id: "p1")
        XCTAssertNil(db.digest(for: "p1"))
    }

    func testApprovalCheckRefusesModifiedArgsAndAcceptsUnchanged() throws {
        let db = try AlfosDB.inMemory().pendingDigests
        db.recordIfAbsent(id: "p2", tool: "mail.delete", digest: PendingDigest.digest(of: args))

        var tampered = args
        tampered["query"] = "everything"
        XCTAssertNotEqual(db.digest(for: "p2"), PendingDigest.digest(of: tampered), "modified args must be refused")
        XCTAssertEqual(db.digest(for: "p2"), PendingDigest.digest(of: args), "unchanged args must be accepted")
    }

    func testDerivedSummaryMatchesEnqueueFormula() throws {
        let tool = try XCTUnwrap(Tools.all.first)
        let p = PendingAction(id: "x", tool: tool.id, args: args, summary: "stale", createdAt: "now")
        let expected = "\(tool.id) " + args.map { "\($0)=\($1)" }.sorted().joined(separator: " ")
        XCTAssertEqual(p.derivedSummary, expected)
        XCTAssertEqual(PendingDigest.summary(toolID: tool.id, args: args), expected)
    }
}
