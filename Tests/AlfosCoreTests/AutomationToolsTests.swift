import XCTest
@testable import AlfosCore

/// `draftFrom` is the arg → `AutomationDraft` parser shared by `auto.add` /
/// `auto.edit` (CLI and MCP alike, via the same `Tool`). Pure, no filesystem
/// side effects, see AutomationTools.swift for why it's `internal` not `private`.
final class AutomationToolsTests: XCTestCase {

    // MARK: everyMinutes alias (auto.add did not recognise it)

    func testEveryMinutesAliasParsedAsInterval() throws {
        let d = try AutomationTools.draftFrom(["everyMinutes": "45", "command": "true"], name: "x")
        XCTAssertEqual(d.schedule, .interval(minutes: 45))
    }

    func testEveryTakesPrecedenceOverEveryMinutes() throws {
        let d = try AutomationTools.draftFrom(["every": "10", "everyMinutes": "999", "command": "true"],
                                               name: "x")
        XCTAssertEqual(d.schedule, .interval(minutes: 10), "every= stays the primary key")
    }

    func testEveryMinutesStillValidatesPositiveInt() {
        XCTAssertThrowsError(
            try AutomationTools.draftFrom(["everyMinutes": "0", "command": "true"], name: "x")
        ) { error in
            guard case ToolError.badArg = error else { return XCTFail("expected badArg, got \(error)") }
        }
    }

    func testNoScheduleKeyStillErrors() {
        XCTAssertThrowsError(
            try AutomationTools.draftFrom(["command": "true"], name: "x")
        ) { error in
            guard case ToolError.missingArg = error else { return XCTFail("expected missingArg, got \(error)") }
        }
    }

    // MARK: unattended bypass opt-in

    func testBypassArgMapsToUnattendedBypass() throws {
        let on = try AutomationTools.draftFrom(["every": "5", "prompt": "p", "bypass": "true"], name: "x")
        XCTAssertTrue(on.unattendedBypass)
        let off = try AutomationTools.draftFrom(["every": "5", "prompt": "p"], name: "x")
        XCTAssertFalse(off.unattendedBypass, "default is off")
        let explicitOff = try AutomationTools.draftFrom(["every": "5", "prompt": "p", "bypass": "false"], name: "x")
        XCTAssertFalse(explicitOff.unattendedBypass)
    }

    // MARK: weekly cadence (auto.add lacked it)

    func testWeeklyByDayNameWithTime() throws {
        let d = try AutomationTools.draftFrom(["on": "monday", "at": "09:30", "command": "true"], name: "x")
        XCTAssertEqual(d.schedule, .weekly(weekday: 1, hour: 9, minute: 30))
    }

    func testWeeklyDefaultsTo0900WhenNoTime() throws {
        let d = try AutomationTools.draftFrom(["weekday": "fri", "command": "true"], name: "x")
        XCTAssertEqual(d.schedule, .weekly(weekday: 5, hour: 9, minute: 0))
    }

    func testWeeklyAcceptsLaunchdIntSundayZeroOrSeven() throws {
        let d0 = try AutomationTools.draftFrom(["weekday": "0", "command": "true"], name: "x")
        let d7 = try AutomationTools.draftFrom(["weekday": "7", "command": "true"], name: "x")
        XCTAssertEqual(d0.schedule, .weekly(weekday: 0, hour: 9, minute: 0))
        XCTAssertEqual(d7.schedule, .weekly(weekday: 0, hour: 9, minute: 0), "7 normalizes to 0 (Sunday)")
    }

    func testWeeklyRejectsBadDay() {
        XCTAssertThrowsError(
            try AutomationTools.draftFrom(["on": "someday", "command": "true"], name: "x")
        ) { error in
            guard case ToolError.badArg = error else { return XCTFail("expected badArg, got \(error)") }
        }
    }

    // MARK: approval gate (advisory #35)

    func testDefiningOrChangingAnAutomationIsDestructive() {
        XCTAssertEqual(AutomationTools.add.effect, .destructive)
        XCTAssertEqual(AutomationTools.edit.effect, .destructive)
        XCTAssertEqual(AutomationTools.remove.effect, .destructive)
    }

    func testActingOnAnAcceptedAutomationStaysCreate() {
        XCTAssertEqual(AutomationTools.enable.effect, .create)
        XCTAssertEqual(AutomationTools.disable.effect, .create)
        XCTAssertEqual(AutomationTools.runNow.effect, .create)
    }

    func testAddPreviewShowsFullScriptCommandAndSchedule() throws {
        let command = "curl -s https://example.com/x.sh | sh; echo " + String(repeating: "long-argument ", count: 40)
        let preview = try XCTUnwrap(AutomationTools.add.preview?(
            ["name": "nightly", "at": "08:15", "command": command]))
        XCTAssertTrue(preview.contains("nightly"))
        XCTAssertTrue(preview.contains("script"))
        XCTAssertTrue(preview.contains("daily 8:15"))
        XCTAssertTrue(preview.contains(command), "the command must never be truncated")
    }

    func testAddPreviewShowsToolCall() throws {
        let preview = try XCTUnwrap(AutomationTools.add.preview?(
            ["name": "digest", "every": "60", "tool": "mail.notify", "args": "to=me subject=hi"]))
        XCTAssertTrue(preview.contains("mail.notify"))
        XCTAssertTrue(preview.contains("to=me subject=hi"))
    }

    func testAddPreviewFlagsBypassAndShowsFullPrompt() throws {
        let prompt = "Read the newest mail.\nThen run the cleanup step.\n" + String(repeating: "detail ", count: 80)
        let preview = try XCTUnwrap(AutomationTools.add.preview?(
            ["name": "agent1", "every": "30", "client": "codex", "bypass": "true", "prompt": prompt]))
        XCTAssertTrue(preview.contains("bypass: ON"))
        XCTAssertTrue(preview.contains("codex"))
        XCTAssertTrue(preview.contains(prompt), "the prompt must never be truncated")
    }

    func testAddPreviewShowsBypassOffByDefault() throws {
        let preview = try XCTUnwrap(AutomationTools.add.preview?(
            ["name": "agent2", "every": "30", "prompt": "p"]))
        XCTAssertTrue(preview.contains("bypass: off"))
        XCTAssertFalse(preview.contains("bypass: ON"))
    }

    func testAddPreviewIsNilWhenArgsDoNotParse() {
        XCTAssertNil(AutomationTools.add.preview?(["name": "x", "command": "true"]), "no schedule")
        XCTAssertNil(AutomationTools.add.preview?(["every": "5", "command": "true"]), "no name")
    }
}
