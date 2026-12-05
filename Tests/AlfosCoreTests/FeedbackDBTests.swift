import XCTest
import Foundation
@testable import AlfosCore

/// The operator-feedback feed (the "boucle descendante"): the invariants the
/// `LooperRunner` injection seam relies on. Exercised against an in-memory
/// `alfos.sqlite` so no on-disk state leaks between runs.
final class FeedbackDBTests: XCTestCase {
    private func db() throws -> FeedbackDB { try AlfosDB.inMemory().feedback }

    /// A targeted answer is injected exactly once, then drops (deliver-once).
    func testAnsweredQuestionDeliversOnce() throws {
        let db = try db()
        let q = FeedbackItem(kind: .question, text: "archive X?", automation: "triage", channel: "cockpit")
        try db.add(q)

        // Open question is NOT injected (no answer yet).
        XCTAssertTrue(try db.pendingInjection(automation: "triage").isEmpty)

        XCTAssertTrue(try db.answer(id: q.id, "oui"))
        let first = try db.pendingInjection(automation: "triage")
        XCTAssertEqual(first.map(\.id), [q.id])

        try db.markInjected(ids: [q.id])
        XCTAssertTrue(try db.pendingInjection(automation: "triage").isEmpty, "answer should deliver only once")
    }

    /// answer() is first-writer-wins (re-harvest of the same reply is a no-op).
    func testAnswerIsIdempotent() throws {
        let db = try db()
        let q = FeedbackItem(kind: .question, text: "?", automation: "L", channel: "mail")
        try db.add(q)
        XCTAssertTrue(try db.answer(id: q.id, "first"))
        XCTAssertFalse(try db.answer(id: q.id, "second"))
        XCTAssertEqual(try db.recent(automation: "L").first?.answer, "first")
    }

    /// A directive with no automation reaches every loop and KEEPS being injected
    /// (standing guidance is not consumed), while a targeted one is scoped.
    func testDirectiveBroadcastVsTargetedAndRepeats() throws {
        let db = try db()
        try db.add(FeedbackItem(kind: .directive, text: "global", automation: nil))
        try db.add(FeedbackItem(kind: .directive, text: "only-A", automation: "A"))

        let a = try db.pendingInjection(automation: "A").map(\.text)
        let b = try db.pendingInjection(automation: "B").map(\.text)
        XCTAssertEqual(Set(a), ["global", "only-A"])
        XCTAssertEqual(b, ["global"])

        // markInjected only touches questions → directives repeat next run.
        try db.markInjected(ids: [])
        XCTAssertEqual(try db.pendingInjection(automation: "B").map(\.text), ["global"], "directives are not consumed")
    }

    /// An expired item is never injected (no acting on a stale "oui").
    func testExpiredItemDropsOut() throws {
        let db = try db()
        let past = Timestamps.iso8601(Date().addingTimeInterval(-3600))
        try db.add(FeedbackItem(kind: .directive, text: "stale", automation: "A", expiresAt: past))
        XCTAssertTrue(try db.pendingInjection(automation: "A").isEmpty)
    }

    /// openQuestions feeds the harvester only the right channel's unanswered Qs.
    func testOpenQuestionsScopedByChannel() throws {
        let db = try db()
        try db.add(FeedbackItem(kind: .question, text: "m", automation: "A", channel: "mail"))
        let answered = FeedbackItem(kind: .question, text: "m2", automation: "A", channel: "mail")
        try db.add(answered); _ = try db.answer(id: answered.id, "done")
        try db.add(FeedbackItem(kind: .question, text: "c", automation: "A", channel: "cockpit"))

        XCTAssertEqual(try db.openQuestions(channel: "mail").map(\.text), ["m"])   // not the answered one
        XCTAssertEqual(try db.openQuestions(channel: "cockpit").map(\.text), ["c"])
    }

    // MARK: - Regression: housekeeping (gc / remove)

    /// gc drops expired items and answered+delivered old questions, keeps the rest.
    func testGCDropsExpiredAndOldDeliveredKeepsActive() throws {
        let db = try db()
        let past = Timestamps.iso8601(Date().addingTimeInterval(-60))
        let old = Timestamps.iso8601(Date().addingTimeInterval(-40 * 86400))   // > retainDays

        try db.add(FeedbackItem(kind: .directive, text: "expired", expiresAt: past))   // dropped
        try db.add(FeedbackItem(kind: .directive, text: "active"))                     // kept
        // answered + injected + old → dropped
        let doneOld = FeedbackItem(id: "old1", kind: .question, text: "q-old", automation: "A",
                                   channel: "cockpit", answer: "yes", createdAt: old,
                                   answeredAt: old, injectedAt: old)
        try db.add(doneOld)
        // answered + injected but recent → kept
        let doneNew = FeedbackItem(id: "new1", kind: .question, text: "q-new", automation: "A",
                                   channel: "cockpit", answer: "yes", injectedAt: Timestamps.now())
        try db.add(doneNew)
        // open question (never injected) → kept regardless of age
        try db.add(FeedbackItem(id: "open1", kind: .question, text: "q-open", automation: "A",
                                channel: "cockpit", createdAt: old))

        let removed = try db.gc(retainDays: 30)
        XCTAssertEqual(removed, 2, "expired directive + old delivered question")
        let kept = Set(try db.recent(automation: nil, limit: 99).map(\.text))
        XCTAssertEqual(kept, ["active", "q-new", "q-open"])
    }

    func testRemoveById() throws {
        let db = try db()
        let d = FeedbackItem(kind: .directive, text: "x")
        try db.add(d)
        try db.remove(id: d.id)
        XCTAssertTrue(try db.recent(automation: nil).isEmpty)
    }

    // MARK: - Regression: injection line format (what the loop reads)

    func testInjectionLineFormat() {
        XCTAssertEqual(FeedbackItem(kind: .directive, text: "stop X").injectionLine, "• [directive] stop X")
        XCTAssertEqual(FeedbackItem(kind: .verdict, text: "refus delete").injectionLine, "• [verdict] refus delete")
        let q = FeedbackItem(id: "ab12", kind: .question, text: "archive?", answer: "oui")
        XCTAssertEqual(q.injectionLine, "• [answer] #ab12 \"archive?\" → oui")
    }
}
