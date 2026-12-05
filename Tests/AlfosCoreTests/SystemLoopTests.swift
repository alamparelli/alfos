import XCTest
@testable import AlfosCore

/// `ensureSystemLoop` must self-heal: a system loop whose definition is intact
/// but whose launchd plist vanished would otherwise never run again (the
/// ask-harvest outage of 2026-10-25). Temporary store and LaunchAgents dir,
/// `launchctl` replaced by a recording stub.
final class SystemLoopTests: XCTestCase {

    private var home: URL!
    private var agents: URL!
    private var calls: [[String]] = []

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory
        home = base.appendingPathComponent("alfos-sysloop-home-\(UUID().uuidString)")
        agents = base.appendingPathComponent("alfos-sysloop-agents-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        setenv("ALFOS_HOME", home.path, 1)
        setenv("ALFOS_LAUNCH_AGENTS_DIR", agents.path, 1)
        calls = []
        LooperEngine.launchctlRunner = { [weak self] args in
            self?.calls.append(args)
            return (0, "")
        }
        LooperEngine.ensureLayout()
    }

    override func tearDownWithError() throws {
        LooperEngine.launchctlRunner = nil
        unsetenv("ALFOS_HOME")
        unsetenv("ALFOS_LAUNCH_AGENTS_DIR")
        try? FileManager.default.removeItem(at: home)
        try? FileManager.default.removeItem(at: agents)
    }

    /// Unique per test process so no real tmux session can collide with it.
    private var loop: String { "sys\(getpid())" }

    private func plistExists() -> Bool {
        FileManager.default.fileExists(atPath: LooperEngine.plistURL(loop).path)
    }

    private func ensure() {
        LooperEngine.ensureSystemLoop(name: loop, tool: "ask.harvest", everyMinutes: 10)
    }

    func testCreatesPlistOnFirstCall() {
        ensure()
        XCTAssertTrue(plistExists())
        XCTAssertTrue(calls.contains { $0.first == "bootstrap" })
    }

    func testIntactLoopIsNoOp() {
        ensure()
        calls = []

        ensure()

        XCTAssertTrue(plistExists())
        XCTAssertTrue(calls.isEmpty, "definition and plist intact, launchctl must not be called")
    }

    func testMissingPlistIsRecreated() throws {
        ensure()
        try FileManager.default.removeItem(at: LooperEngine.plistURL(loop))
        calls = []

        ensure()

        XCTAssertTrue(plistExists(), "a missing plist must be rewritten")
        XCTAssertTrue(calls.contains { $0.first == "bootstrap" }, "and the agent bootstrapped")
    }
}
