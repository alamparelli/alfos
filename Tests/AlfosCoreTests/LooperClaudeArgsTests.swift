import XCTest
@testable import AlfosCore

/// Unattended permission posture of a looper `claude` session: since Claude Code
/// 2.1.257 a read outside the working directories prompts the human, which for a
/// scheduled run means a push notification and a stall of up to hours. The
/// looper must widen the working dirs (loop folder + owner-declared addDirs) and
/// auto-deny any remaining prompt through a PermissionRequest hook.
final class LooperClaudeArgsTests: XCTestCase {

    func testAutoModeWithSettingsAndAddDirs() {
        let args = LooperClaudeArgs.permissionArgs(
            unattendedBypass: false, model: "sonnet", loopDir: "/home/alfos/automations/x",
            cwd: "/home/Dev/proj", addDirs: ["~/Vault", "/home/Dev/proj", " /home/other "],
            settingsFile: "/run/x.claude-settings.json")
        XCTAssertEqual(Array(args.prefix(4)), ["--permission-mode", "auto", "--settings", "/run/x.claude-settings.json"])
        let home = NSHomeDirectory()
        XCTAssertEqual(Array(args.dropFirst(4)),
                       ["--add-dir", "/home/alfos/automations/x", "--add-dir", "\(home)/Vault", "--add-dir", "/home/other"],
                       "loop folder first, tilde expanded, trimmed, cwd itself skipped")
        XCTAssertFalse(args.contains("--dangerously-skip-permissions"))
    }

    func testLoopDirSkippedWhenItIsTheCwd() {
        let dirs = LooperClaudeArgs.extraDirs(loopDir: "/a/loops/x", cwd: "/a/loops/x", addDirs: ["/a/loops/x", "/b"])
        XCTAssertEqual(dirs, ["/b"])
    }

    func testUnattendedBypassEmitsOnlyTheFlag() {
        for model in ["opus", "haiku"] {
            let args = LooperClaudeArgs.permissionArgs(
                unattendedBypass: true, model: model, loopDir: "/l", cwd: "/c", addDirs: ["/d"], settingsFile: "/s")
            XCTAssertEqual(args, ["--dangerously-skip-permissions"], "bypass never prompts, so no hook and no add-dir")
        }
    }

    func testHaikuWithoutBypassKeepsTheSettingsPosture() {
        let args = LooperClaudeArgs.permissionArgs(
            unattendedBypass: false, model: "haiku", loopDir: "/l", cwd: "/c", addDirs: ["/d"], settingsFile: "/s")
        XCTAssertFalse(args.contains("--dangerously-skip-permissions"), "a model name never implies the bypass")
        XCTAssertEqual(args, ["--permission-mode", "auto", "--settings", "/s", "--add-dir", "/l", "--add-dir", "/d"])
    }

    func testSettingsJSONIsADenyingPermissionRequestHook() throws {
        let data = LooperClaudeArgs.unattendedSettingsJSON.data(using: .utf8)!
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let hooks = try XCTUnwrap((o["hooks"] as? [String: Any])?["PermissionRequest"] as? [[String: Any]])
        let cmd = try XCTUnwrap((hooks.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String)
        XCTAssertTrue(cmd.hasPrefix("printf '%s' '"), "dependency-free inline printf")
        // The printed payload must itself be the documented decision object.
        let payload = cmd.dropFirst("printf '%s' '".count).dropLast().replacingOccurrences(of: "'\\''", with: "'")
        let d = try XCTUnwrap(JSONSerialization.jsonObject(with: payload.data(using: .utf8)!) as? [String: Any])
        let out = try XCTUnwrap(d["hookSpecificOutput"] as? [String: Any])
        XCTAssertEqual(out["hookEventName"] as? String, "PermissionRequest")
        let decision = try XCTUnwrap(out["decision"] as? [String: Any])
        XCTAssertEqual(decision["behavior"] as? String, "deny")
        XCTAssertEqual(decision["message"] as? String, LooperClaudeArgs.denyMessage)
    }
}
