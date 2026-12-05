import XCTest
@testable import AlfosCore

/// `alfos uninstall` (B10). Everything runs in a temp HOME, temp ALFOS_HOME and
/// temp LaunchAgents dir, with `launchctl` replaced by a recording stub.
final class UninstallerTests: XCTestCase {

    private var home: URL!
    private var data: URL!
    private var agents: URL!
    private var calls: [[String]] = []
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let base = fm.temporaryDirectory
        home = base.appendingPathComponent("alfos-un-home-\(UUID().uuidString)")
        data = base.appendingPathComponent("alfos-un-data-\(UUID().uuidString)")
        agents = base.appendingPathComponent("alfos-un-agents-\(UUID().uuidString)")
        for d in [home!, data!, agents!] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        setenv("ALFOS_HOME", data.path, 1)
        setenv("ALFOS_LAUNCH_AGENTS_DIR", agents.path, 1)
        calls = []
        LooperEngine.launchctlRunner = { [weak self] args in
            self?.calls.append(args)
            return (0, "")
        }
    }

    override func tearDownWithError() throws {
        LooperEngine.launchctlRunner = nil
        unsetenv("ALFOS_HOME")
        unsetenv("ALFOS_LAUNCH_AGENTS_DIR")
        for d in [home!, data!, agents!] { try? fm.removeItem(at: d) }
    }

    private func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    private func write(_ text: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private var claudeJSON: URL { home.appendingPathComponent(".claude.json") }
    private var codexTOML: URL { home.appendingPathComponent(".codex/config.toml") }
    private var geminiJSON: URL { home.appendingPathComponent(".gemini/settings.json") }
    private var cliLink: URL { home.appendingPathComponent(".local/bin/alfos") }
    private var token: URL { data.appendingPathComponent(".license/token.json") }

    private func newPlist() -> URL { agents.appendingPathComponent("\(LooperEngine.launchdLabelPrefix).foo.plist") }
    private func legacyPlist() -> URL { agents.appendingPathComponent("\(LooperEngine.legacyLaunchdLabelPrefix).bar.plist") }
    private var otherPlist: URL { agents.appendingPathComponent("com.example.other.plist") }

    /// Full fake installation. `.claude.json` has no backup (entry removal path),
    /// the Codex TOML has a backup holding its pre-Alfos content (restore path).
    private func installFixture() throws {
        try write("x", to: newPlist())
        try write("x", to: legacyPlist())
        try write("x", to: otherPlist)

        try write("""
            {"mcpServers":{"other":{"command":"o"},"alfos":{"command":"/x/alfos-mcp"}}}
            """, to: claudeJSON)

        try write("[mcp_servers.keep]\ncommand = \"k\"\n", to: codexTOML)
        try MCPConfigWriter.mergeTOML(at: codexTOML, command: "/x/alfos-mcp")

        try fm.createDirectory(at: cliLink.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: cliLink.path,
                                  withDestinationPath: "/Applications/Alfos.app/Contents/Helpers/alfos")
        try write("{}", to: token)
    }

    func testRunUnwiresEverythingButKeepsData() throws {
        try installFixture()
        let report = Uninstaller.run(home: home, purge: false)

        XCTAssertFalse(exists(newPlist()))
        XCTAssertFalse(exists(legacyPlist()))
        XCTAssertTrue(exists(otherPlist))
        XCTAssertEqual(calls.filter { $0.first == "bootout" }.count, 2)

        XCTAssertFalse(MCPConfigWriter.jsonHasServer(at: claudeJSON))
        let servers = (try JSONSerialization.jsonObject(with: Data(contentsOf: claudeJSON))
                       as? [String: Any])?["mcpServers"] as? [String: Any]
        XCTAssertNotNil(servers?["other"])

        // Restored from backup: only the pre-Alfos table remains and the backup is gone.
        XCTAssertFalse(MCPConfigWriter.tomlHasServer(at: codexTOML))
        let toml = try String(contentsOf: codexTOML, encoding: .utf8)
        XCTAssertTrue(toml.contains("[mcp_servers.keep]"))
        XCTAssertFalse(exists(codexTOML.appendingPathExtension("alfos-backup")))

        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: cliLink.path))
        XCTAssertFalse(exists(token))
        XCTAssertTrue(exists(data))
        XCTAssertFalse(report.lines.isEmpty)
    }

    func testPurgeDeletesDataDirectory() throws {
        try installFixture()
        _ = Uninstaller.run(home: home, purge: true)
        XCTAssertFalse(exists(data))
    }

    func testRegularFileAtCLIPathIsLeftAlone() throws {
        try write("#!/bin/sh\n", to: cliLink)
        _ = Uninstaller.run(home: home, purge: false)
        XCTAssertEqual(try String(contentsOf: cliLink, encoding: .utf8), "#!/bin/sh\n")
    }

    func testForeignSymlinkIsLeftAlone() throws {
        try fm.createDirectory(at: cliLink.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: cliLink.path, withDestinationPath: "/opt/homebrew/bin/alfos")
        _ = Uninstaller.run(home: home, purge: false)
        XCTAssertEqual(try? fm.destinationOfSymbolicLink(atPath: cliLink.path), "/opt/homebrew/bin/alfos")
    }

    func testRemovalWithoutBackupKeepsOtherEntries() throws {
        try write("""
            {"mcpServers":{"other":{"command":"o"},"alfos":{"command":"a"}},"theme":"dark"}
            """, to: geminiJSON)
        XCTAssertTrue(try MCPConfigWriter.removeJSONServer(at: geminiJSON))
        XCTAssertFalse(MCPConfigWriter.jsonHasServer(at: geminiJSON))
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: geminiJSON)) as? [String: Any]
        XCTAssertEqual(root?["theme"] as? String, "dark")
        XCTAssertNotNil((root?["mcpServers"] as? [String: Any])?["other"])
        XCTAssertFalse(try MCPConfigWriter.removeJSONServer(at: geminiJSON))   // nothing left to remove
    }

    func testTOMLRemovalWithoutBackupDropsTableAndSubtables() throws {
        try write("""
            [mcp_servers.keep]
            command = "k"

            [mcp_servers.alfos]
            command = "a"
            args = []

            [mcp_servers.alfos.tools.x]
            approval = "approve"

            [other]
            v = 1

            """, to: codexTOML)
        XCTAssertTrue(try MCPConfigWriter.removeTOMLServer(at: codexTOML))
        let toml = try String(contentsOf: codexTOML, encoding: .utf8)
        XCTAssertFalse(toml.contains("alfos"))
        XCTAssertTrue(toml.contains("[mcp_servers.keep]"))
        XCTAssertTrue(toml.contains("[other]"))
        XCTAssertFalse(try MCPConfigWriter.removeTOMLServer(at: codexTOML))
    }
}
