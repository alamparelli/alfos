import XCTest
@testable import AlfosCore

/// The A.2 precedence matrix: deny-floor → rules → slider default.
final class ActionPolicyTests: XCTestCase {
    private func decide(_ toolID: String, _ effect: Effect, _ mode: AutonomyMode,
                        rules: [PolicyRule] = [], args: [String: String] = [:],
                        mutationsToday: Int = 0, cap: Int = .max) -> ActionPolicy.Outcome {
        ActionPolicy.evaluate(toolID: toolID, effect: effect, args: args, mode: mode,
                              rules: rules, mutationsToday: mutationsToday, dailyCap: cap)
    }

    // MARK: - Slider defaults (no rules)

    func testSliderDefaults() {
        for m in AutonomyMode.allCases {
            XCTAssertEqual(decide("mail.search", .read, m).decision, .auto, "reads always run (\(m))")
        }
        XCTAssertEqual(decide("reminder.add", .create, .panic).decision, .ask)
        XCTAssertEqual(decide("reminder.add", .create, .guarded).decision, .auto)
        XCTAssertEqual(decide("reminder.add", .create, .yolo).decision, .auto)

        XCTAssertEqual(decide("mail.delete", .destructive, .panic).decision, .ask)
        XCTAssertEqual(decide("mail.delete", .destructive, .guarded).decision, .ask)
        XCTAssertEqual(decide("mail.delete", .destructive, .yolo).decision, .auto)
    }

    // MARK: - Deny-floor (absolute)

    func testDenyBeatsEverythingIncludingYolo() {
        let deny = PolicyRule(id: "D1", toolPattern: "mail.delete", match: ["from": "boss"], decision: .deny)
        let o = decide("mail.delete", .destructive, .yolo, rules: [deny], args: ["from": "boss@corp.com"])
        XCTAssertEqual(o.decision, .deny)
        XCTAssertEqual(o.ruleID, "D1")
    }

    func testDenyCanBlockARead() {
        let deny = PolicyRule(account: "Personal", toolPattern: "mail.*", decision: .deny)
        let o = decide("mail.search", .read, .guarded, rules: [deny], args: ["account": "Personal"])
        XCTAssertEqual(o.decision, .deny)
    }

    func testDenyBeatsMoreSpecificAllow() {
        let allow = PolicyRule(toolPattern: "mail.archive", match: ["from": "news.example.com"], decision: .allow)
        let deny  = PolicyRule(toolPattern: "mail.*", decision: .deny)
        let o = decide("mail.archive", .destructive, .guarded, rules: [allow, deny], args: ["from": "news.example.com"])
        XCTAssertEqual(o.decision, .deny)
    }

    func testDisabledRuleIgnored() {
        let deny = PolicyRule(enabled: false, toolPattern: "mail.delete", decision: .deny)
        XCTAssertEqual(decide("mail.delete", .destructive, .yolo, rules: [deny]).decision, .auto)
    }

    // MARK: - Allow rules (Guarded only, cap-bounded)

    func testAllowAutoApprovesInGuarded() {
        let allow = PolicyRule(id: "A1", toolPattern: "mail.archive", match: ["from": "news.example.com"], decision: .allow)
        let o = decide("mail.archive", .destructive, .guarded, rules: [allow], args: ["from": "sender@news.example.com"])
        XCTAssertEqual(o.decision, .auto)
        XCTAssertEqual(o.ruleID, "A1")
        XCTAssertEqual(o.reason, "rule_allow:A1")
    }

    func testAllowSuspendedInPanic() {
        let allow = PolicyRule(toolPattern: "mail.archive", decision: .allow)
        XCTAssertEqual(decide("mail.archive", .destructive, .panic, rules: [allow]).decision, .ask)
    }

    func testAllowBoundedByDailyCap() {
        let allow = PolicyRule(toolPattern: "mail.archive", decision: .allow)
        let o = decide("mail.archive", .destructive, .guarded, rules: [allow],
                       mutationsToday: 100, cap: 100)
        XCTAssertEqual(o.decision, .ask)
        XCTAssertEqual(o.reason, "cap_reached")
    }

    // MARK: - Ask rules

    func testAskRuleForcesConfirmOnAnAutoCreate() {
        let ask = PolicyRule(toolPattern: "reminder.add", decision: .ask)
        // a create in Guarded would be auto; the ask-rule flips it to ask.
        XCTAssertEqual(decide("reminder.add", .create, .guarded, rules: [ask]).decision, .ask)
    }

    // MARK: - Matching

    func testToolPrefixMatch() {
        let deny = PolicyRule(toolPattern: "mail.*", decision: .deny)
        XCTAssertEqual(decide("mail.send", .destructive, .yolo, rules: [deny]).decision, .deny)
        XCTAssertEqual(decide("cal.add", .create, .guarded, rules: [deny]).decision, .auto, "no match → slider")
    }

    func testAccountScopeMismatchDoesNotApply() {
        let deny = PolicyRule(account: "Work", toolPattern: "mail.delete", decision: .deny)
        XCTAssertEqual(decide("mail.delete", .destructive, .guarded, rules: [deny], args: ["account": "Personal"]).decision, .ask)
    }

    func testFromMatchIsCaseInsensitiveSubstring() {
        let allow = PolicyRule(toolPattern: "mail.archive", match: ["from": "EXAMPLE"], decision: .allow)
        XCTAssertEqual(decide("mail.archive", .destructive, .guarded, rules: [allow], args: ["from": "newsletter@news.example.com"]).decision, .auto)
    }

    // MARK: - Guarded naming

    func testGuardedRawValue() {
        XCTAssertEqual(AutonomyMode.guarded.rawValue, "guarded")
    }

    func testLegacyConfigDecodesToGuarded() throws {
        let legacyJSON = #"{"autonomyMode": "copilote"}"# // legacy name, pre-0.4.0
        let cfg = try JSONDecoder().decode(HarnessConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(cfg.autonomyMode, .guarded)
        let written = String(decoding: try JSONEncoder().encode(cfg), as: UTF8.self)
        XCTAssertTrue(written.contains("\"guarded\""))
    }
}
