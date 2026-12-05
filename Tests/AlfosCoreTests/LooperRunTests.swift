import XCTest
@testable import AlfosCore

/// Two regressions from the same screenshot:
///  • bug #1, stopping a HEADLESS agent loop (SIGTERM → exit 143) showed a red
///    "✗ exit 143" error instead of a neutral "stopped". `lastOutcome` must be
///    three-valued and forgive 143/137 for any agent loop, not just visible ones.
///  • bug #2, a PAUSED loop still ran (launchd auto-reloads the lingering plist
///    at login; the plist has no `enabled` flag). `runOnce` must gate on the
///    per-machine pause state unless a human forced the run ("Run now").
final class LooperRunTests: XCTestCase {

    // MARK: bug #1, a stop is neutral, not a failure

    private func agent(visible: Bool, exit ec: Int?) -> Automation {
        Automation(name: "x", kind: .agent, prompt: "p", command: nil, model: "opus",
                   client: "claude", effort: nil, cwd: nil, schedule: .interval(minutes: 60),
                   visible: visible, screen: nil, notifyOnFail: false, enabled: true,
                   running: false, lastRun: nil, lastExit: ec)
    }

    func testStopIsNeutralForHeadlessAgent() {
        // The exact bug: a headless agent loop stopped via SIGTERM (143) / SIGKILL
        // (137) must read as .stopped, not .failed (pre-fix it was a red error).
        XCTAssertEqual(agent(visible: false, exit: 143).lastOutcome, .stopped)
        XCTAssertEqual(agent(visible: false, exit: 137).lastOutcome, .stopped)
        XCTAssertEqual(agent(visible: false, exit: 143).lastRunOK, true,
                       "a stop is not a failure, so it must not light the attention dot")
    }

    func testStopIsNeutralForVisibleAgent() {
        XCTAssertEqual(agent(visible: true, exit: 143).lastOutcome, .stopped)
    }

    func testCleanAndFailedOutcomes() {
        XCTAssertEqual(agent(visible: false, exit: 0).lastOutcome, .ok)
        XCTAssertEqual(agent(visible: false, exit: 124).lastOutcome, .failed,
                       "the anti-stuck timeout (124) is a genuine failure")
        XCTAssertNil(agent(visible: false, exit: nil).lastOutcome, "never ran")
        XCTAssertNil(agent(visible: false, exit: nil).lastRunOK)
    }

    func testScriptNonzeroIsAlwaysFailure() {
        // Script / tool loops have no supervisor teardown, even 143 is a failure.
        let s = Automation(name: "s", kind: .script, prompt: nil, command: "x", model: nil,
                           client: "claude", effort: nil, cwd: nil, schedule: .interval(minutes: 60),
                           visible: false, screen: nil, notifyOnFail: false, enabled: true,
                           running: false, lastRun: nil, lastExit: 143)
        XCTAssertEqual(s.lastOutcome, .failed)
    }

    // MARK: bug #2, a paused loop must not run when launchd fires it

    func testPausedLoopSkipsUnlessForced() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("alfos-looptest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        setenv("ALFOS_HOME", home.path, 1)
        defer { unsetenv("ALFOS_HOME"); try? FileManager.default.removeItem(at: home) }

        LooperEngine.ensureLayout()
        let name = "paused-probe"
        let sentinel = home.appendingPathComponent("ran.txt")

        // Write a SCRIPT loop by hand (no launchctl side effects) whose command
        // drops a sentinel file iff it actually executes.
        let loopDir = home.appendingPathComponent("automations/\(name)")
        try FileManager.default.createDirectory(at: loopDir, withIntermediateDirectories: true)
        let obj: [String: Any] = [
            "name": name, "kind": "script",
            "command": "printf ran > \(sentinel.path)",
            "schedule": ["type": "interval", "everyMinutes": 60],
        ]
        try JSONSerialization.data(withJSONObject: obj)
            .write(to: loopDir.appendingPathComponent("loop.json"))

        // Pause it: enabled=false in the per-machine runtime state.
        let stateDir = home.appendingPathComponent(".runtime/state")
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["enabled": false])
            .write(to: stateDir.appendingPathComponent("\(name).json"))

        // launchd-style fire (no --force): must SKIP, exit 0, and NOT execute.
        XCTAssertEqual(LooperRunner.runOnce(name: name), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sentinel.path),
                       "a paused loop fired by launchd must not execute")

        // Human "Run now" (--force): overrides the pause and runs.
        XCTAssertEqual(LooperRunner.runOnce(name: name, force: true), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sentinel.path),
                      "forced Run now overrides the pause gate")
    }
}
