import XCTest
@testable import AlfosCore

/// The wall-clock guard on `OSAScript.run` (a wedged AppleScript could hang a run): a wedged AppleScript must not
/// hang the harness forever. Uses a bare `delay` (no app events, no TCC prompt)
/// so the test is deterministic and offline.
final class OSAScriptTests: XCTestCase {

    override func setUpWithError() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["ALFOS_CI"] != nil,
                      "osascript tests need Apple Events access; skipped under ALFOS_CI")
    }

    func testTimeoutKillsHungScript() {
        let start = Date()
        let r = OSAScript.run("on run argv\ndelay 5\nreturn \"done\"\nend run", [], timeout: 1)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertFalse(r.ok)
        XCTAssertTrue(r.error.contains("timed out"), "got: \(r.error)")
        XCTAssertLessThan(elapsed, 4, "should return near the 1s deadline, not after the 5s delay")
    }

    func testFastScriptCompletesNormally() {
        let r = OSAScript.run("on run argv\nreturn \"hi\"\nend run", [], timeout: 10)
        XCTAssertTrue(r.ok, "error: \(r.error)")
        XCTAssertEqual(r.output, "hi")
    }
}
