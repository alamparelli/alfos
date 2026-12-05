import XCTest
import Foundation
import GRDB
@testable import AlfosCore

/// Tamper evidence for the audit log: hash-chained rows and `verifyChain()`.
final class AuditChainTests: XCTestCase {
    /// In-memory audit table with the production migration, plus the raw queue so
    /// tests can tamper with rows. (`AlfosDB` does not expose its queue.)
    private struct Fixture {
        let dbQueue: DatabaseQueue
        let audit: AuditDB
    }

    private func makeDB() throws -> Fixture {
        var migrator = DatabaseMigrator()
        AuditDB.registerMigrations(&migrator)
        let queue = try GRDBQueue.openInMemory(migrator: migrator)
        return Fixture(dbQueue: queue, audit: AuditDB(queue: queue))
    }

    private func appendThree(_ audit: AuditDB) throws {
        try audit.append(action: "send", accountId: "a", details: ["to": "x"], outcome: "sent")
        try audit.append(action: "delete", accountId: nil, details: [:], outcome: "executed", reason: "rule_allow:1")
        try audit.append(action: "read", accountId: "b", details: ["k": "v", "a": "b"], outcome: "ok")
    }

    func testThreeEntriesVerify() throws {
        let audit = try makeDB().audit
        try appendThree(audit)
        let report = try audit.verifyChain()
        XCTAssertEqual(report, AuditChainReport(verified: 3, legacy: 0, firstBreakRowID: nil))
        XCTAssertTrue(report.isIntact)
    }

    func testEmptyLogIsIntact() throws {
        let report = try makeDB().audit.verifyChain()
        XCTAssertEqual(report, AuditChainReport(verified: 0, legacy: 0, firstBreakRowID: nil))
    }

    /// Break semantics: the first row whose stored hash no longer matches its own
    /// fields (or whose prev_hash no longer matches the previous row). Editing row 2
    /// breaks AT row 2, with 1 row verified before it.
    func testEditedRowBreaksAtThatRow() throws {
        let db = try makeDB()
        try appendThree(db.audit)
        try db.dbQueue.write { try $0.execute(sql: "UPDATE audit SET outcome = 'denied' WHERE rowid = 2;") }
        let report = try db.audit.verifyChain()
        XCTAssertEqual(report.firstBreakRowID, 2)
        XCTAssertEqual(report.verified, 1)
        XCTAssertFalse(report.isIntact)
    }

    func testDeletedMiddleRowBreaksAtNextRow() throws {
        let db = try makeDB()
        try appendThree(db.audit)
        try db.dbQueue.write { try $0.execute(sql: "DELETE FROM audit WHERE rowid = 2;") }
        let report = try db.audit.verifyChain()
        XCTAssertEqual(report.firstBreakRowID, 3)
        XCTAssertEqual(report.verified, 1)
    }

    func testLegacyRowsAreCountedNotBroken() throws {
        let db = try makeDB()
        try db.dbQueue.write {
            try $0.execute(sql: """
                INSERT INTO audit (timestamp, actor, action, account_id, outcome, reason, details)
                VALUES ('2026-01-01T00:00:00Z', 'mcp', 'old', NULL, 'ok', NULL, '{}');
                """)
        }
        try db.audit.append(action: "a", accountId: nil, outcome: "ok")
        try db.audit.append(action: "b", accountId: nil, outcome: "ok")
        let report = try db.audit.verifyChain()
        XCTAssertEqual(report, AuditChainReport(verified: 2, legacy: 1, firstBreakRowID: nil))
    }

    func testNullHashAfterHashedRowIsABreak() throws {
        let db = try makeDB()
        try appendThree(db.audit)
        try db.dbQueue.write { try $0.execute(sql: "UPDATE audit SET hash = NULL WHERE rowid = 3;") }
        let report = try db.audit.verifyChain()
        XCTAssertEqual(report.firstBreakRowID, 3)
        XCTAssertEqual(report.verified, 2)
    }

    func testCanonicalPayloadIgnoresDetailKeyOrder() {
        let a = ["b": "2", "a": "1", "c": "3"]
        let b = ["c": "3", "a": "1", "b": "2"]
        XCTAssertEqual(AuditDB.canonicalDetails(a), "a=1\nb=2\nc=3")
        XCTAssertEqual(AuditDB.canonicalDetails(a), AuditDB.canonicalDetails(b))
        let h1 = AuditDB.chainHash(prevHash: "", timestamp: "t", actor: "x", action: "y", accountId: nil,
                                   outcome: "o", reason: nil, details: a)
        let h2 = AuditDB.chainHash(prevHash: "", timestamp: "t", actor: "x", action: "y", accountId: nil,
                                   outcome: "o", reason: nil, details: b)
        XCTAssertEqual(h1, h2)
        XCTAssertEqual(h1.count, 64)
        XCTAssertEqual(AuditDB.chainPayload(prevHash: "p", timestamp: "t", actor: "x", action: "y",
                                            accountId: "acc", outcome: "o", reason: "r", details: a),
                       "p\nt\nx\ny\nacc\no\nr\na=1\nb=2\nc=3")
    }
}
