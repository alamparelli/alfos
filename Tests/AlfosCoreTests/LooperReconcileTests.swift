import XCTest
@testable import AlfosCore

/// Orphan reconciliation (a run orphaned by an app restart during teardown): a supervisor killed before teardown leaves a
/// leaked lock + orphan tmux + stale state. `reconcileOrphans` must recover the
/// outcome and free the lock for a DEAD owner, and never touch a LIVE run.
final class LooperReconcileTests: XCTestCase {

    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("alfos-recon-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        setenv("ALFOS_HOME", home.path, 1)
        LooperEngine.ensureLayout()
    }

    override func tearDownWithError() throws {
        unsetenv("ALFOS_HOME")
        try? FileManager.default.removeItem(at: home)
    }

    private var runDir: URL { home.appendingPathComponent(".runtime/run") }
    private var stateDir: URL { home.appendingPathComponent(".runtime/state") }

    /// Plant a `<name>.lock.d/pid` holding `pid`, plus an optional `.done` marker.
    private func plantLock(_ name: String, pid: Int32, done: String?) throws {
        let lock = runDir.appendingPathComponent("\(name).lock.d")
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
        try Data("\(pid)".utf8).write(to: lock.appendingPathComponent("pid"))
        if let done {
            try Data(done.utf8).write(to: runDir.appendingPathComponent("\(name).done"))
        }
    }

    /// A PID that is guaranteed dead: run /usr/bin/true and let it exit.
    private func deadPid() -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try? p.run()
        p.waitUntilExit()
        return p.processIdentifier
    }

    func testRecoversOrphanWithDoneMarker() throws {
        try plantLock("brief", pid: deadPid(), done: "0")

        LooperEngine.reconcileOrphans()

        XCTAssertFalse(FileManager.default.fileExists(atPath: runDir.appendingPathComponent("brief.lock.d").path),
                       "the leaked lock must be freed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: runDir.appendingPathComponent("brief.done").path),
                       "the consumed done marker must be removed")
        let st = try JSONSerialization.jsonObject(
            with: Data(contentsOf: stateDir.appendingPathComponent("brief.json"))) as? [String: Any]
        XCTAssertEqual(st?["lastExit"] as? Int, 0, "the succeeded run's outcome must be recovered")
        XCTAssertNotNil(st?["lastRun"] as? String, "lastRun must be stamped from the done marker")
    }

    func testLeavesLiveRunUntouched() throws {
        // Our own PID is alive → a genuine in-flight run.
        try plantLock("live", pid: ProcessInfo.processInfo.processIdentifier, done: "0")

        LooperEngine.reconcileOrphans()

        XCTAssertTrue(FileManager.default.fileExists(atPath: runDir.appendingPathComponent("live.lock.d").path),
                      "a live run's lock must NOT be reaped")
        XCTAssertTrue(FileManager.default.fileExists(atPath: runDir.appendingPathComponent("live.done").path),
                      "a live run's artifacts must be left in place")
    }

    func testReapsCrashedRunWithoutFabricatingSuccess() throws {
        // Dead owner, NO done marker → the run hard-crashed mid-flight.
        try plantLock("crashed", pid: deadPid(), done: nil)

        LooperEngine.reconcileOrphans()

        XCTAssertFalse(FileManager.default.fileExists(atPath: runDir.appendingPathComponent("crashed.lock.d").path),
                       "the leaked lock must be freed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateDir.appendingPathComponent("crashed.json").path),
                       "no outcome must be fabricated for a run that never signalled done")
    }

    func testPreservesEnabledFlagOnRecovery() throws {
        // A paused loop that orphaned a run: recovery must merge, not clobber enabled.
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["enabled": false])
            .write(to: stateDir.appendingPathComponent("keep.json"))
        try plantLock("keep", pid: deadPid(), done: "0")

        LooperEngine.reconcileOrphans()

        let st = try JSONSerialization.jsonObject(
            with: Data(contentsOf: stateDir.appendingPathComponent("keep.json"))) as? [String: Any]
        XCTAssertEqual(st?["enabled"] as? Bool, false, "reconciliation must not clobber the pause flag")
        XCTAssertEqual(st?["lastExit"] as? Int, 0)
    }
}
