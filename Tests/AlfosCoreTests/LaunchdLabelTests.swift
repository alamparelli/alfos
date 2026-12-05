import XCTest
@testable import AlfosCore

/// Launchd label migration (B5b): `eu.lamparelli.looper.<name>` plists become
/// `be.obsidian-it.alf.looper.<name>`. Every test runs in a temporary store and
/// LaunchAgents dir, with `launchctl` replaced by a recording stub.
final class LaunchdLabelTests: XCTestCase {

    private var home: URL!
    private var agents: URL!
    private var calls: [[String]] = []

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory
        home = base.appendingPathComponent("alfos-label-home-\(UUID().uuidString)")
        agents = base.appendingPathComponent("alfos-label-agents-\(UUID().uuidString)")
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
    private var loop: String { "x\(getpid())" }

    private func legacyPlist(_ name: String) -> URL {
        agents.appendingPathComponent("\(LooperEngine.legacyLaunchdLabelPrefix).\(name).plist")
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func writeLegacyPlist(_ name: String) throws {
        try Data("legacy".utf8).write(to: legacyPlist(name))
    }

    /// Hand-written script loop definition (no launchctl side effects).
    private func writeLoop(_ name: String) throws {
        let dir = home.appendingPathComponent("automations/\(name)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let obj: [String: Any] = [
            "name": name, "kind": "script", "command": "true",
            "schedule": ["type": "interval", "everyMinutes": 60],
        ]
        try JSONSerialization.data(withJSONObject: obj).write(to: dir.appendingPathComponent("loop.json"))
    }

    private func fileSet() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: agents.path)) ?? []).sorted()
    }

    /// Bootout calls whose target is the given plist file (matched by file name,
    /// since the temp dir may be listed through a /private symlink).
    private func bootouts(of plist: URL) -> [[String]] {
        calls.filter { $0.first == "bootout" && $0.contains { $0.hasSuffix("/" + plist.lastPathComponent) } }
    }

    func testLabelUsesNewPrefix() {
        XCTAssertEqual(LooperEngine.launchdLabel("x"), "be.obsidian-it.alf.looper.x")
    }

    func testLegacyPlistIsRenamed() throws {
        try writeLoop(loop)
        try writeLegacyPlist(loop)

        LooperEngine.migrateLegacyLabels(force: true)

        XCTAssertFalse(exists(legacyPlist(loop)), "the legacy plist must be removed")
        XCTAssertTrue(exists(LooperEngine.plistURL(loop)), "the plist must be rewritten under the new label")
        let legacyName = legacyPlist(loop).lastPathComponent
        let outIdx = calls.firstIndex { $0.first == "bootout" && $0.contains { $0.hasSuffix("/" + legacyName) } }
        let inIdx = calls.firstIndex { $0.first == "bootstrap" }
        XCTAssertNotNil(outIdx, "the legacy agent must be booted out by its legacy path")
        XCTAssertNotNil(inIdx, "the new agent must be bootstrapped")
        if let outIdx, let inIdx { XCTAssertLessThan(outIdx, inIdx) }
    }

    func testLegacyPlistWithoutDefinitionIsRemoved() throws {
        try writeLegacyPlist(loop)

        LooperEngine.migrateLegacyLabels(force: true)

        XCTAssertFalse(exists(legacyPlist(loop)))
        XCTAssertFalse(exists(LooperEngine.plistURL(loop)), "no definition means no new plist")
        XCTAssertEqual(bootouts(of: legacyPlist(loop)).count, 1)
        XCTAssertFalse(calls.contains { $0.first == "bootstrap" })
    }

    func testRunningLoopIsLeftIntact() throws {
        try writeLoop(loop)
        try writeLegacyPlist(loop)
        let lock = home.appendingPathComponent(".runtime/run/\(loop).lock.d")
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
        try Data("\(getpid())".utf8).write(to: lock.appendingPathComponent("pid"))

        LooperEngine.migrateLegacyLabels(force: true)

        XCTAssertTrue(exists(legacyPlist(loop)), "a running loop must keep its legacy plist")
        XCTAssertTrue(bootouts(of: legacyPlist(loop)).isEmpty)
        XCTAssertFalse(exists(LooperEngine.plistURL(loop)))
    }

    func testSecondRunIsNoOp() throws {
        try writeLoop(loop)
        try writeLegacyPlist(loop)
        LooperEngine.migrateLegacyLabels(force: true)
        let filesAfterFirst = fileSet()
        calls = []

        LooperEngine.migrateLegacyLabels(force: true)

        XCTAssertTrue(calls.isEmpty, "nothing left to migrate, launchctl must not be called")
        XCTAssertEqual(fileSet(), filesAfterFirst)
    }

    func testEnvironmentGuardBlocksWithoutForce() throws {
        try writeLoop(loop)
        try writeLegacyPlist(loop)

        LooperEngine.migrateLegacyLabels()

        XCTAssertTrue(exists(legacyPlist(loop)), "ALFOS_HOME set without force must be a no-op")
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(fileSet(), ["\(LooperEngine.legacyLaunchdLabelPrefix).\(loop).plist"])
    }
}
