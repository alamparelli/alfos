import XCTest
@testable import AlfosCore

final class MCPConfigWriterTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mcpcfg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }
    private func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }
    private func backupExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathExtension("alfos-backup").path)
    }

    // MARK: JSON

    func testJSONCreatesFileAndParentsWhenAbsent() throws {
        let url = dir.appendingPathComponent("a/b/claude.json")   // parents missing too
        let r = try MCPConfigWriter.mergeJSON(at: url, command: "/x/alfos-mcp")
        XCTAssertEqual(r, .added)
        XCTAssertTrue(MCPConfigWriter.jsonHasServer(at: url))
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let alfos = (obj["mcpServers"] as! [String: Any])["alfos"] as! [String: Any]
        XCTAssertEqual(alfos["command"] as? String, "/x/alfos-mcp")
    }

    func testJSONPreservesOtherKeysAndServersThenUpdatesWithBackup() throws {
        let url = dir.appendingPathComponent("settings.json")
        let seed: [String: Any] = [
            "ui": ["theme": "dark"],
            "mcpServers": ["other": ["command": "/bin/other"]],
        ]
        try JSONSerialization.data(withJSONObject: seed).write(to: url)

        let r1 = try MCPConfigWriter.mergeJSON(at: url, command: "/x/alfos-mcp")
        XCTAssertEqual(r1, .added)                       // alfos was absent
        var obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        var servers = obj["mcpServers"] as! [String: Any]
        XCTAssertNotNil(servers["other"], "other server preserved")
        XCTAssertNotNil(obj["ui"], "unrelated top-level key preserved")
        XCTAssertNotNil(servers["alfos"])

        let r2 = try MCPConfigWriter.mergeJSON(at: url, command: "/y/alfos-mcp")
        XCTAssertEqual(r2, .updated)                     // alfos now existed
        XCTAssertTrue(backupExists(url), "backup written before edit")
        obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        servers = obj["mcpServers"] as! [String: Any]
        XCTAssertEqual((servers["alfos"] as! [String: Any])["command"] as? String, "/y/alfos-mcp")
        XCTAssertNotNil(servers["other"], "other server still preserved after update")
    }

    func testJSONHasServerFalseForMissingFile() {
        XCTAssertFalse(MCPConfigWriter.jsonHasServer(at: dir.appendingPathComponent("nope.json")))
    }

    // MARK: TOML

    func testTOMLCreatesFileWhenAbsent() throws {
        let url = dir.appendingPathComponent("sub/config.toml")
        let r = try MCPConfigWriter.mergeTOML(at: url, command: "/x/alfos-mcp")
        XCTAssertEqual(r, .added)
        let text = try read(url)
        XCTAssertTrue(text.contains("[mcp_servers.alfos]"))
        XCTAssertTrue(text.contains("command = \"/x/alfos-mcp\""))
        XCTAssertTrue(MCPConfigWriter.tomlHasServer(at: url))
    }

    func testTOMLAppendsKeepingOtherTables() throws {
        let url = dir.appendingPathComponent("config.toml")
        try """
        [projects."/Users/me"]
        trust_level = "trusted"

        [tui]
        x = 1
        """.write(to: url, atomically: true, encoding: .utf8)

        let r = try MCPConfigWriter.mergeTOML(at: url, command: "/x/alfos-mcp")
        XCTAssertEqual(r, .added)
        let text = try read(url)
        XCTAssertTrue(text.contains("[projects.\"/Users/me\"]"), "other table preserved")
        XCTAssertTrue(text.contains("[tui]"), "other table preserved")
        XCTAssertTrue(text.contains("[mcp_servers.alfos]"))
        XCTAssertTrue(text.contains("command = \"/x/alfos-mcp\""))
    }

    /// The real Codex case: an existing (stale) block plus a user subtable. We must
    /// swap the command and keep both the subtable and unrelated tables intact.
    func testTOMLReplacesCommandKeepingSubtableAndOtherTables() throws {
        let url = dir.appendingPathComponent("config.toml")
        try """
        [mcp_servers.alfos]
        command = "/OLD/AlfosMCPBridge"
        args = []

        [mcp_servers.alfos.tools.how_it_works]
        approval_mode = "approve"

        [tui]
        x = 1
        """.write(to: url, atomically: true, encoding: .utf8)

        let r = try MCPConfigWriter.mergeTOML(at: url, command: "/NEW/alfos-mcp")
        XCTAssertEqual(r, .updated)
        let text = try read(url)
        XCTAssertTrue(text.contains("command = \"/NEW/alfos-mcp\""))
        XCTAssertFalse(text.contains("/OLD/AlfosMCPBridge"), "stale command replaced")
        XCTAssertTrue(text.contains("[mcp_servers.alfos.tools.how_it_works]"), "user subtable kept")
        XCTAssertTrue(text.contains("approval_mode = \"approve\""))
        XCTAssertTrue(text.contains("[tui]"), "unrelated table kept")
        XCTAssertTrue(text.contains("args = []"), "sibling key kept")
        XCTAssertTrue(backupExists(url))
    }

    func testTOMLInsertsCommandWhenBlockHasNone() throws {
        let url = dir.appendingPathComponent("config.toml")
        try """
        [mcp_servers.alfos]
        args = []
        """.write(to: url, atomically: true, encoding: .utf8)

        let r = try MCPConfigWriter.mergeTOML(at: url, command: "/x/alfos-mcp")
        XCTAssertEqual(r, .updated)
        let text = try read(url)
        XCTAssertTrue(text.contains("command = \"/x/alfos-mcp\""))
        XCTAssertTrue(text.contains("args = []"))
    }

    func testTOMLHasServerFalseForMissingFile() {
        XCTAssertFalse(MCPConfigWriter.tomlHasServer(at: dir.appendingPathComponent("nope.toml")))
    }
}
