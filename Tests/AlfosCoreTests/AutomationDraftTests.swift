import XCTest
@testable import AlfosCore

/// JSON parity for the looper-engine port: `AutomationDraft` must serialize the
/// SAME loop schema the old bash `looper add/edit` wrote, and `edit` must
/// preserve keys it doesn't model (the bash patched fields individually via jq).
final class AutomationDraftTests: XCTestCase {

    // MARK: add, agent

    func testAgentAddObject() {
        let d = AutomationDraft(
            name: "veille",
            work: .agent(prompt: "check X", model: "claude-opus-4-8", client: "claude", effort: "high",
                         visible: false, screen: 1),
            schedule: .interval(minutes: 120),
            cwd: "/tmp", enabled: true)
        let o = d.addObject()
        XCTAssertEqual(o["name"] as? String, "veille")
        // 0.3.4: prompt lives in AGENT.md, enabled in per-machine runtime state.
        // Neither rides in loop.json anymore.
        XCTAssertNil(o["prompt"], "prompt → AGENT.md, not loop.json")
        XCTAssertEqual(d.agentPrompt, "check X")
        XCTAssertNil(o["enabled"], "enabled → runtime state, not loop.json")
        XCTAssertEqual(o["model"] as? String, "claude-opus-4-8")
        XCTAssertEqual(o["client"] as? String, "claude")
        XCTAssertEqual(o["effort"] as? String, "high")
        XCTAssertEqual(o["visible"] as? Bool, false)
        XCTAssertEqual(o["screen"] as? Int, 1)
        XCTAssertEqual(o["timeoutSeconds"] as? Int, 0)
        XCTAssertEqual(o["cwd"] as? String, "/tmp")
        XCTAssertNil(o["kind"], "agent loops carry no kind key (read() defaults to agent)")
        let s = o["schedule"] as? [String: Any]
        XCTAssertEqual(s?["type"] as? String, "interval")
        XCTAssertEqual(s?["everyMinutes"] as? Int, 120)
    }

    func testAddDirsRoundTrip() {
        // 0.3.29: extra directories a claude session may touch without a prompt.
        // Stored tilde-expanded and trimmed; empty → key omitted; edit removes it.
        let home = NSHomeDirectory()
        let d = AutomationDraft(
            name: "x",
            work: .agent(prompt: "p", model: "sonnet", client: "claude", effort: nil, visible: false, screen: nil),
            schedule: .interval(minutes: 60), addDirs: AutomationDraft.parseDirs("~/Vault, /tmp/a ,, "))
        XCTAssertEqual(d.addObject()["addDirs"] as? [String], ["\(home)/Vault", "/tmp/a"])
        XCTAssertNil(AutomationDraft(name: "x", work: d.work, schedule: d.schedule).addObject()["addDirs"])
        let cleared = AutomationDraft(name: "x", work: d.work, schedule: d.schedule)
            .applied(to: ["name": "x", "addDirs": ["/old"]])
        XCTAssertNil(cleared["addDirs"], "edit with no dirs clears the key")
        XCTAssertEqual(d.applied(to: ["name": "x"])["addDirs"] as? [String], ["\(home)/Vault", "/tmp/a"])
    }

    func testAgentAddStripsEmptyEffortAndScreen() {
        let d = AutomationDraft(
            name: "x",
            work: .agent(prompt: "p", model: "claude-sonnet-4-6", client: "claude", effort: nil,
                         visible: true, screen: nil),
            schedule: .calendar(hour: 9, minute: 5))
        let o = d.addObject()
        XCTAssertNil(o["effort"])
        XCTAssertNil(o["screen"])
        XCTAssertNil(o["cwd"], "no cwd → key omitted (runtime defaults to \\$HOME)")
        let s = o["schedule"] as? [String: Any]
        XCTAssertEqual(s?["type"] as? String, "calendar")
        XCTAssertEqual(s?["hour"] as? Int, 9)
        XCTAssertEqual(s?["minute"] as? Int, 5)
    }

    // MARK: add, script / tool

    func testScriptAddObject() {
        let d = AutomationDraft(
            name: "backup",
            work: .script(command: "rsync a b", notifyOnFail: true),
            schedule: .hours([8, 12, 16], minute: 0))
        let o = d.addObject()
        XCTAssertEqual(o["kind"] as? String, "script")
        XCTAssertEqual(o["command"] as? String, "rsync a b")
        XCTAssertEqual(o["notifyOnFail"] as? Bool, true)
        XCTAssertNil(o["prompt"])
        let s = o["schedule"] as? [String: Any]
        XCTAssertEqual(s?["type"] as? String, "hours")
        XCTAssertEqual(s?["hours"] as? [Int], [8, 12, 16])
    }

    func testToolAddMaterializesAsScriptCommand() {
        let d = AutomationDraft(
            name: "triage",
            work: .tool(tool: "mail.search", args: "query=foo", notifyOnFail: false),
            schedule: .interval(minutes: 60))
        let o = d.addObject()
        XCTAssertEqual(o["kind"] as? String, "script", "tool loops store as script kind")
        let cmd = o["command"] as? String ?? ""
        XCTAssertTrue(cmd.contains("run mail.search"))
        XCTAssertTrue(cmd.contains("query=foo"))
        // read() re-derives .tool from a script command that runs `alfos run …`.
        XCTAssertTrue(cmd.contains("alfos"))
    }

    // MARK: unattended bypass <-> "dangerous" key

    func testUnattendedBypassSerialisesAsDangerousKey() {
        let work = AutomationDraft.Work.agent(prompt: "p", model: "sonnet", client: "claude", effort: nil,
                                              visible: false, screen: nil)
        let on = AutomationDraft(name: "x", work: work, schedule: .interval(minutes: 60), unattendedBypass: true)
        XCTAssertEqual(on.addObject()["dangerous"] as? Bool, true)
        XCTAssertEqual(on.applied(to: ["name": "x"])["dangerous"] as? Bool, true)
        let off = AutomationDraft(name: "x", work: work, schedule: .interval(minutes: 60))
        XCTAssertFalse(off.unattendedBypass, "default is off")
        XCTAssertNil(off.addObject()["dangerous"], "absent key = false")
        XCTAssertNil(off.applied(to: ["name": "x", "dangerous": true])["dangerous"], "edit with bypass off clears the key")
    }

    func testAbsentDangerousKeyDecodesAsNoBypass() throws {
        let base: [String: Any] = ["name": "byp", "schedule": ["type": "interval", "everyMinutes": 5]]
        for (obj, expected) in [(base, false), (base.merging(["dangerous": true]) { _, n in n }, true)] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("byp-\(UUID().uuidString).json")
            try JSONSerialization.data(withJSONObject: obj).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            XCTAssertEqual(try XCTUnwrap(LooperEngine.read(url)).unattendedBypass, expected)
        }
    }

    // MARK: edit, overlay preserves unmodeled keys

    func testEditPreservesClientSystemTimeout() {
        let existing: [String: Any] = [
            "name": "veille", "prompt": "old", "model": "claude-opus-4-8",
            "client": "codex", "system": true, "timeoutSeconds": 300,
            "visible": true, "enabled": true,
            "schedule": ["type": "interval", "everyMinutes": 60],
        ]
        let d = AutomationDraft(
            // Editing without changing the client: draftFrom resolves it to the
            // existing value (codex), so the draft carries codex through.
            name: "veille",
            work: .agent(prompt: "new", model: "claude-sonnet-4-6", client: "codex", effort: nil,
                         visible: false, screen: nil),
            schedule: .interval(minutes: 30))
        let o = d.applied(to: existing)
        // Edited fields change…
        XCTAssertEqual(d.agentPrompt, "new", "the new prompt → AGENT.md")
        XCTAssertEqual(o["model"] as? String, "claude-sonnet-4-6")
        XCTAssertEqual(o["visible"] as? Bool, false)
        XCTAssertEqual((o["schedule"] as? [String: Any])?["everyMinutes"] as? Int, 30)
        // …unmodeled fields survive.
        XCTAssertEqual(o["client"] as? String, "codex")
        XCTAssertEqual(o["system"] as? Bool, true)
        XCTAssertEqual(o["timeoutSeconds"] as? Int, 300)
        // …while the migrated-out keys are dropped from loop.json on edit.
        XCTAssertNil(o["prompt"], "prompt migrated out to AGENT.md")
        XCTAssertNil(o["enabled"], "enabled migrated out to runtime state")
    }

    func testEditClearsEffortWhenNil() {
        let existing: [String: Any] = [
            "name": "x", "prompt": "p", "model": "m", "effort": "high",
            "visible": true, "schedule": ["type": "interval", "everyMinutes": 60],
        ]
        let d = AutomationDraft(
            name: "x",
            work: .agent(prompt: "p", model: "m", client: "claude", effort: nil, visible: true, screen: nil),
            schedule: .interval(minutes: 60))
        let o = d.applied(to: existing)
        XCTAssertNil(o["effort"], "nil effort removes the key (bash del(.effort))")
    }

    // MARK: round-trip through read()

    func testAddObjectRoundTripsThroughRead() throws {
        let d = AutomationDraft(
            name: "rt",
            work: .agent(prompt: "hi", model: "claude-opus-4-8", client: "claude", effort: "medium",
                         visible: false, screen: nil),
            schedule: .interval(minutes: 45))
        let data = try JSONSerialization.data(withJSONObject: d.addObject())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rt.json")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let a = try XCTUnwrap(LooperEngine.read(url))
        XCTAssertEqual(a.name, "rt")
        XCTAssertEqual(a.kind, .agent)
        // The prompt no longer rides in loop.json (it lives in AGENT.md), so a bare
        // loop.json round-trip carries the config fields only; the draft holds the
        // prompt destined for AGENT.md.
        XCTAssertEqual(d.agentPrompt, "hi")
        XCTAssertEqual(a.effort, "medium")
        XCTAssertEqual(a.visible, false)
        XCTAssertEqual(a.schedule, .interval(minutes: 45))
    }

    // MARK: system loops (hidden plumbing)

    func testSystemFlagRoundTripsThroughRead() throws {
        func write(_ obj: [String: Any], _ name: String) throws -> URL {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).json")
            try JSONSerialization.data(withJSONObject: obj).write(to: url)
            return url
        }
        let base: [String: Any] = ["name": "sysloop", "kind": "script", "command": "x",
                                    "schedule": ["type": "interval", "everyMinutes": 10]]
        let sysURL = try write(base.merging(["system": true]) { _, n in n }, "sysloop")
        let plainURL = try write(base, "plainloop")
        defer { try? FileManager.default.removeItem(at: sysURL); try? FileManager.default.removeItem(at: plainURL) }

        XCTAssertEqual(try XCTUnwrap(LooperEngine.read(sysURL)).isSystem, true)
        XCTAssertEqual(try XCTUnwrap(LooperEngine.read(plainURL)).isSystem, false, "absent system key → false")
    }

    // MARK: weekly cadence (auto.add lacked it)

    func testWeeklyScheduleSerializes() {
        let d = AutomationDraft(name: "w", work: .script(command: "true", notifyOnFail: false),
                                schedule: .weekly(weekday: 3, hour: 8, minute: 15))
        let s = d.addObject()["schedule"] as? [String: Any]
        XCTAssertEqual(s?["type"] as? String, "weekly")
        XCTAssertEqual(s?["weekday"] as? Int, 3)
        XCTAssertEqual(s?["hour"] as? Int, 8)
        XCTAssertEqual(s?["minute"] as? Int, 15)
    }

    func testWeeklyScheduleDecodesFromReadNotFallingToInterval() throws {
        // The read() type-switch has a `default` that yields .interval; a weekly
        // config MUST be decoded explicitly, not silently misread (auto.add had no weekly cadence).
        let obj: [String: Any] = ["name": "wk", "kind": "script", "command": "x",
                                  "schedule": ["type": "weekly", "weekday": 6, "hour": 7, "minute": 45]]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wk-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: obj).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try XCTUnwrap(LooperEngine.read(url)).schedule, .weekly(weekday: 6, hour: 7, minute: 45))
    }
}
