import XCTest
@testable import AlfosCore

/// Command line and permission posture of an unattended Mistral Vibe run.
final class LooperVibeArgsTests: XCTestCase {

    private func command(bypass: Bool = false, model: String = "", effort: String? = nil,
                         addDirs: [String] = []) -> [String] {
        LooperVibeArgs.command(unattendedBypass: bypass, model: model, effort: effort,
                               loopDir: "/loops/x", cwd: "/loops/x", addDirs: addDirs, timeout: 600)
    }

    func testVibeIsAKnownClient() {
        XCTAssertTrue(Automation.supportedClients.contains("vibe"))
        XCTAssertEqual(AgentClients.find("vibe").id, "vibe", "must not fall back to claude")
        XCTAssertFalse(AgentClients.find("vibe").supportsLiveView, "vibe -p renders nothing live")
    }

    func testDefaultPostureIsSmartApprove() {
        XCTAssertEqual(command(), [
            "env", "VIBE_BYPASS_TOOL_PERMISSIONS=false", "vibe", "-p",
            "--approval-policy", "smart-approve", "--workdir", "/loops/x", "--trust", "--time-limit", "600"])
    }

    /// A user config with bypass_tool_permissions=true beats --approval-policy,
    /// so the override must be there whatever the posture.
    func testUserConfigCannotBypassPermissions() {
        for bypass in [true, false] {
            XCTAssertEqual(Array(command(bypass: bypass).prefix(3)),
                           ["env", "VIBE_BYPASS_TOOL_PERMISSIONS=false", "vibe"])
        }
    }

    func testOnlyTheOptInAutoApproves() {
        XCTAssertTrue(command(bypass: true).contains("auto-approve"))
        XCTAssertFalse(command().contains("auto-approve"))
    }

    func testModelEffortAndDirsAreForwarded() {
        let c = command(model: "mistral-large-4-0", effort: "high", addDirs: ["/vault"])
        XCTAssertEqual(Array(c.suffix(6)),
                       ["--add-dir", "/vault", "--model", "mistral-large-4-0", "--thinking", "high"])
    }

    /// Regression: every client used to default to Claude's "sonnet".
    func testDefaultModelFollowsTheClient() throws {
        XCTAssertEqual(try model(["client": "vibe"]), "")
        XCTAssertEqual(try model(["client": "codex"]), "")
        XCTAssertEqual(try model([:]), "sonnet")
        XCTAssertEqual(try model(["client": "vibe", "model": "m"]), "m")
    }

    func testSwitchingClientDropsTheOldModel() throws {
        let claude = Automation(name: "x", kind: .agent, prompt: "p", command: nil, model: "opus",
                                client: "claude", effort: nil, cwd: nil, schedule: .interval(minutes: 60),
                                visible: false, screen: nil, notifyOnFail: false, enabled: true,
                                running: false, lastRun: nil, lastExit: nil)
        XCTAssertEqual(try model(["client": "vibe"], existing: claude), "")
        XCTAssertEqual(try model([:], existing: claude), "opus")
    }

    private func model(_ extra: [String: String], existing: Automation? = nil) throws -> String {
        let args = ["name": "x", "every": "60", "prompt": "p"].merging(extra) { $1 }
        let draft = try AutomationTools.draftFrom(args, name: "x", existing: existing)
        guard case let .agent(_, model, _, _, _, _) = draft.work else { throw ToolError.badArg("not an agent") }
        return model
    }
}
