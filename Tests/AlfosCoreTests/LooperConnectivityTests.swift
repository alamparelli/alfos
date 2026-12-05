import XCTest
@testable import AlfosCore

/// The connectivity guard: an API-backed agent loop must not START offline and
/// must ABORT if the machine sleeps / loses the network mid-run, while local
/// script loops keep running offline. `ALFOS_FORCE_OFFLINE=1` drives the real
/// `runOnce` path deterministically without pulling the network down.
final class LooperConnectivityTests: XCTestCase {

    // MARK: pure watchdog decision

    func testSleptDecisionFromPollGap() {
        // A poll gap far larger than the 2s cadence ⇒ the supervisor was frozen
        // by system sleep; a normal gap must not trip the abort.
        XCTAssertFalse(LooperConnectivity.slept(gap: 2))
        XCTAssertFalse(LooperConnectivity.slept(gap: LooperConnectivity.sleepJumpThreshold))
        XCTAssertTrue(LooperConnectivity.slept(gap: LooperConnectivity.sleepJumpThreshold + 1))
        XCTAssertTrue(LooperConnectivity.slept(gap: 600))   // 10-min sleep
    }

    // MARK: outcome mapping, offline is neutral, never a red failure

    private func agent(exit ec: Int?) -> Automation {
        Automation(name: "x", kind: .agent, prompt: "p", command: nil, model: "opus",
                   client: "claude", effort: nil, cwd: nil, schedule: .interval(minutes: 60),
                   visible: false, screen: nil, notifyOnFail: false, enabled: true,
                   running: false, lastRun: nil, lastExit: ec)
    }

    func testOfflineExitIsNeutralOutcomeForAgent() {
        let ec = Int(LooperConnectivity.exitOffline)
        XCTAssertEqual(agent(exit: ec).lastOutcome, .offline)
        XCTAssertEqual(agent(exit: ec).lastRunOK, true,
                       "an offline skip/abort is transient, not a failure, no attention dot")
    }

    func testOfflineExitIsFailureForScript() {
        // Script loops never consult the guard; a 75 from a script is a genuine
        // failure, not our neutral offline sentinel.
        let s = Automation(name: "s", kind: .script, prompt: nil, command: "x", model: nil,
                           client: "claude", effort: nil, cwd: nil, schedule: .interval(minutes: 60),
                           visible: false, screen: nil, notifyOnFail: false, enabled: true,
                           running: false, lastRun: nil, lastExit: Int(LooperConnectivity.exitOffline))
        XCTAssertEqual(s.lastOutcome, .failed)
    }

    // MARK: end-to-end runOnce behavior under a forced-offline network

    /// Build an isolated ALFOS_HOME with one loop written by hand (no launchctl).
    private func sandbox(_ body: (URL, String) -> Void) {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("alfos-nettest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        setenv("ALFOS_HOME", home.path, 1)
        setenv("ALFOS_FORCE_OFFLINE", "1", 1)
        defer {
            unsetenv("ALFOS_HOME"); unsetenv("ALFOS_FORCE_OFFLINE")
            try? FileManager.default.removeItem(at: home)
        }
        LooperEngine.ensureLayout()
        body(home, home.appendingPathComponent("ran.txt").path)
    }

    private func writeLoop(_ home: URL, _ name: String, _ obj: [String: Any]) {
        let dir = home.appendingPathComponent("automations/\(name)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: obj)
            .write(to: dir.appendingPathComponent("loop.json"))
    }

    private func stateExit(_ home: URL, _ name: String) -> Int? {
        let url = home.appendingPathComponent(".runtime/state/\(name).json")
        guard let d = try? Data(contentsOf: url),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return o["lastExit"] as? Int
    }

    func testAgentLoopSkipsWhenOffline() {
        sandbox { home, _ in
            let name = "offline-agent"
            writeLoop(home, name, [
                "name": name, "kind": "agent", "prompt": "do a thing", "client": "claude",
                "schedule": ["type": "interval", "everyMinutes": 60],
            ])
            // launchd-style fire while offline: must SKIP (return 0, no spawn) and
            // record the neutral offline outcome so the cockpit explains itself.
            XCTAssertEqual(LooperRunner.runOnce(name: name), 0)
            XCTAssertEqual(stateExit(home, name), Int(LooperConnectivity.exitOffline),
                           "an offline agent run is recorded as the neutral offline outcome")
            // The pre-flight skip fires BEFORE the lock, so no run artifacts leak.
            let lock = home.appendingPathComponent(".runtime/run/\(name).lock.d")
            XCTAssertFalse(FileManager.default.fileExists(atPath: lock.path),
                           "offline skip must return before acquiring the run lock")
        }
    }

    func testScriptLoopRunsWhenOffline() {
        sandbox { home, sentinel in
            let name = "offline-script"
            writeLoop(home, name, [
                "name": name, "kind": "script",
                "command": "printf ran > \(sentinel)",
                "schedule": ["type": "interval", "everyMinutes": 60],
            ])
            // Script loops are exempt from the connectivity gate, they may do
            // purely-local work and must execute even with no network.
            XCTAssertEqual(LooperRunner.runOnce(name: name), 0)
            XCTAssertTrue(FileManager.default.fileExists(atPath: sentinel),
                          "a script loop must run offline (never gated on the network)")
        }
    }
}
