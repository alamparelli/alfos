import Foundation
import AlfosCore

// MARK: - Helpers

func errPrint(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

func resolveConfigDir(_ override: String?) -> URL {
    if let o = override { return URL(fileURLWithPath: o) }
    // Canonical home (~/alfos, honoring ALFOS_HOME), the SAME dir the cockpit and
    // MCP server use, so approvals/config the CLI (and looper-run automations) touch
    // surface in the menu-bar cockpit. Must NOT diverge to the legacy
    // ~/Library/Application Support/alfos, or CLI-queued approvals become invisible.
    return ConfigDir.url
}

/// CLI audit writes go through the shared `AuditLog` singleton (one source of
/// truth across CLI, cockpit, and MCP shim).
func logAudit(action: String, outcome: String, reason: String?, details: [String: String]) {
    AuditLog.shared.log(actor: "cli", action: action, details: details, outcome: outcome, reason: reason)
}

/// Parse `key=value` pairs. As a convenience for large / multiline / quoting-hostile
/// values (e.g. an email body full of `"` and `'`), a `key-file=PATH` pair reads the
/// file at PATH and assigns its contents to `key`. This lets agents pass a body via a
/// file path instead of inlining it in a shell-quoted argument, where an embedded `"`
/// would silently truncate the value at the quote. An explicit `key=` wins if both are
/// given. A `key-file=` whose file can't be read is a hard error (exit 1) rather than a
/// silently empty value.
func parseKV(_ items: [String]) -> [String: String] {
    var kv: [String: String] = [:]
    var fromFile: [String: String] = [:]   // base key -> path
    for a in items {
        guard let eq = a.firstIndex(of: "=") else { continue }
        let key = String(a[..<eq])
        let val = String(a[a.index(after: eq)...])
        if key.hasSuffix("-file"), key.count > 5 {
            fromFile[String(key.dropLast(5))] = val
        } else {
            kv[key] = val
        }
    }
    for (key, path) in fromFile where kv[key] == nil {
        let expanded = (path as NSString).expandingTildeInPath
        guard let contents = try? String(contentsOfFile: expanded, encoding: .utf8) else {
            errPrint("❌ \(key)-file: cannot read file at \(path)")
            exit(1)
        }
        kv[key] = contents
    }
    return kv
}

func listTools() {
    for t in Tools.all {
        let name = t.id.padding(toLength: 20, withPad: " ", startingAt: 0)
        let tag: String
        switch t.effect {
        case .read:        tag = "           "
        case .create:      tag = "[create]   "
        case .destructive: tag = "[approval] "
        }
        print("\(name)\(tag)\(t.summary)")
    }
}

func usage() {
    print("""
    alfos, the Alfos harness CLI (tools, approvals, audit, automations)
    Commands:
      tools                          list available tools
      run <tool> key=value ...       run a tool (destructive tool -> approval queue)
                                     use key-file=PATH to load a value from a file
                                     (e.g. body-file=digest.md), avoids shell-quoting
                                     truncation on bodies containing " or '
      approvals                      list pending actions
      approve <id>                   (human-only, approve in the cockpit menu bar)
      reject <id> [--reason text]    reject a pending action (removes it from the queue)
      audit [--limit N]              recent journal
      audit --verify                 verify the audit hash chain (exit 2 if broken)
      autonomy [panic|guarded|yolo] show / lower autonomy (raising is human-only, via cockpit)
      rules                          list policy rules
      rule deny tool=<pat> [k=v...]  add a deny rule (allow/ask rules are human-only, via cockpit)
      permissions [--json]           show TCC access for this identity (read-only, no prompt)
      bootstrap-permissions [--json] one-shot: request every TCC access autonomy needs (Mac mini setup)
      uninstall [--purge] [--yes]    remove LaunchAgents, MCP wiring and the CLI link; --purge also deletes ~/alfos
    Automations (looper engine) are tools: alfos run auto.list / auto.add / auto.log …
    Global options: --config-dir <path>
    """)
}

// MARK: - Arg parsing (flags can appear anywhere)

var argv = Array(CommandLine.arguments.dropFirst())

func popValue(_ name: String) -> String? {
    guard let i = argv.firstIndex(of: name), i + 1 < argv.count else { return nil }
    let v = argv[i + 1]
    argv.removeSubrange(i...(i + 1))
    return v
}

func popFlag(_ name: String) -> Bool {
    guard let i = argv.firstIndex(of: name) else { return false }
    argv.remove(at: i)
    return true
}

let configOverride = popValue("--config-dir")
let rejectReason = popValue("--reason")
let jsonOut = popFlag("--json")
let auditLimit = Int(popValue("--limit") ?? "") ?? 20
let auditVerify = popFlag("--verify")
let configDir = resolveConfigDir(configOverride)

guard let cmd = argv.first else { usage(); exit(0) }
argv.removeFirst()

switch cmd {
case "tools":
    listTools()

case "run":
    guard let id = argv.first else { errPrint("usage: alfos run <tool> key=value..."); exit(1) }
    argv.removeFirst()
    // "tools" isn't a harness tool (no dot-namespaced id ever is) - agents and
    // AGENT.md templates sometimes call `alfos run tools` expecting discovery;
    // alias it to `alfos tools` instead of erroring (`alfos run tools` was rejected as an unknown tool).
    if id == "tools" { listTools(); exit(0) }
    guard let tool = Tools.find(id) else { errPrint("unknown tool: \(id)"); exit(1) }
    let kv = parseKV(argv)
    // The decision (validate → queue-or-execute), audit, and YOLO gate all live
    // in the shared runner so the CLI and the MCP shim behave identically.
    switch HarnessRunner.run(tool, args: kv, actor: "cli", configDir: configDir) {
    case .executed(let output):
        print(output.isEmpty ? "✅ ok" : output)
        exit(0)
    case .pending(let pid, let preview):
        print("⏸  destructive action pending, id=\(pid)")
        if let preview { print("    impact: \(preview)") }
        print("    → approve or reject in the Alfos cockpit (menu bar, human-only)")
        exit(2)
    case .error(let msg):
        errPrint("❌ \(msg)")
        exit(1)
    }

case "approvals":
    let items = PendingStore(configDir: configDir).list()
    if items.isEmpty { print("(no pending actions)") }
    for p in items { print("\(p.id)  \(p.createdAt)  \(p.summary)") }

case "approve":
    // Self-approve is never allowed: the agent cannot execute its own queued action.
    let id = argv.first ?? ""
    logAudit(action: "approve", outcome: "denied", reason: "human_only",
             details: id.isEmpty ? [:] : ["id": id])
    errPrint("⛔ Approve is human-only: approve it in the Alfos cockpit (menu bar). The agent cannot self-execute.")
    exit(1)

case "reject":
    guard let id = argv.first, !id.isEmpty else {
        errPrint("usage: alfos reject <id> [--reason text]")
        exit(1)
    }
    let store = PendingStore(configDir: configDir)
    guard store.get(id) != nil else {
        errPrint("❌ no pending action with id \(id)")
        exit(1)
    }
    let reason = rejectReason ?? "agent_rejected"
    logAudit(action: "reject", outcome: "rejected", reason: reason, details: ["id": id])
    store.remove(id)
    print("🚫 rejected \(id)")

case "audit":
    if auditVerify {
        do {
            guard let report = try AuditLog.shared.verifyChain() else {
                errPrint("audit journal unavailable")
                exit(1)
            }
            if let row = report.firstBreakRowID {
                print("audit chain BROKEN at row \(row) (\(report.verified) verified before it)")
                exit(2)
            }
            print("audit chain OK: \(report.verified) entries verified, \(report.legacy) legacy entries")
        } catch {
            errPrint("audit verify failed: \(error)")
            exit(1)
        }
        break
    }
    let entries = AuditLog.shared.recent(limit: auditLimit)
    if entries.isEmpty { print("(audit empty)") }
    for e in entries {
        print("\(e.timestamp)  \(e.actor)  \(e.action)  → \(e.outcome)\(e.reason.map { "  (\($0))" } ?? "")")
    }

case "autonomy", "mode":
    // Reading is open; an agent may LOWER autonomy (re-engage guardrails) but
    // never RAISE it, raising (guarded, yolo) is human-only via the cockpit.
    switch argv.first?.lowercased() {
    case nil:
        let m = HarnessConfig.load().autonomyMode
        print("autonomy: \(m.displayName), \(m.blurb)")
    case let v?:
        guard let target = AutonomyMode(rawValue: v) else {
            errPrint("usage: alfos autonomy [panic|guarded|yolo]   (raising is human-only, via the cockpit)")
            exit(1)
        }
        var cfg = HarnessConfig.load()
        switch cfg.requestAutonomyFromAgent(target) {
        case .applied:
            cfg.save()
            logAudit(action: "set_autonomy", outcome: "executed", reason: "cli:\(target.rawValue)", details: [:])
            print("autonomy: \(target.displayName), \(target.blurb)")
        case .refusedHumanOnly:
            // Refused, and recorded. An agent trying to self-elevate is exactly
            // the kind of event the audit trail must surface.
            logAudit(action: "set_autonomy", outcome: "denied", reason: "human_only",
                     details: ["requested": target.rawValue])
            errPrint("⛔ Raising autonomy to \(target.displayName) is human-only: do it in the Alfos cockpit (menu bar). The agent can only lower it.")
            exit(1)
        }
    }

case "rules":
    let rs = RuleStore.shared.all()
    if rs.isEmpty { print("(no rules)") }
    for r in rs {
        let flag = r.enabled ? " " : "✗"
        let scope = r.account.map { " @\($0)" } ?? ""
        let m = r.match.isEmpty ? "" : "  " + r.match.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ")
        print("\(r.id) \(flag) [\(r.decision.rawValue)] \(r.toolPattern)\(scope)\(m)")
    }

case "rule":
    // The agent surface may only ADD DENY rules (tightening is always safe).
    // Creating allow/ask, which would let MORE run unattended, is human-only,
    // done in the cockpit. Removing / toggling rules is likewise human-only here.
    switch argv.first?.lowercased() {
    case "deny":
        argv.removeFirst()
        let kv = parseKV(argv)
        guard let toolPat = kv["tool"] else {
            errPrint("usage: alfos rule deny tool=<pat> [account=] [from=] [subjectContains=] ..."); exit(1)
        }
        var match = kv
        for k in ["tool", "account", "decision"] { match.removeValue(forKey: k) }
        let r = PolicyRule(account: kv["account"], toolPattern: toolPat, match: match,
                           decision: .deny, source: .user)
        RuleStore.shared.upsert(r)
        logAudit(action: "rule_add", outcome: "executed", reason: "deny",
                 details: ["id": r.id, "tool": toolPat])
        let scope = kv["account"].map { " @\($0)" } ?? ""
        let m = match.isEmpty ? "" : "  " + match.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ")
        print("✅ deny rule added: \(r.id)  \(toolPat)\(scope)\(m)")
    case "allow", "ask":
        logAudit(action: "rule_add", outcome: "denied", reason: "human_only",
                 details: ["decision": argv.first ?? ""])
        errPrint("⛔ Creating an allow/ask rule is human-only: add it in the Alfos cockpit (Settings → Policy). The agent may only add deny rules.")
        exit(1)
    default:
        errPrint("usage: alfos rule deny tool=<pat> [account=] [match k=v ...]")
        exit(1)
    }

case "imap-verify":
    // Read-only IMAP connectivity + auth check for a configured archive account
    // (LOGIN then LOGOUT, touches no mail). The destructive archive path is
    // `alfos run mail.archive`, which is gated + audited like every other
    // mutating tool; there is deliberately NO un-gated archive subcommand.
    let kv = parseKV(argv)
    guard let acct = kv["account"] else {
        errPrint("usage: alfos imap-verify account=\"<Mail acct>\""); exit(1)
    }
    guard let ia = HarnessConfig.load().imapAccounts.first(where: { $0.mailAccountName == acct }) else {
        errPrint("no imapAccount for \"\(acct)\": add it in Settings → Archive"); exit(1)
    }
    guard let pw = Keychain.password(account: ia.email) else {
        errPrint("no app password in Keychain for \(ia.email)"); exit(1)
    }
    do {
        try IMAPClient.verifyLogin(host: ia.host, port: UInt16(ia.port), email: ia.email, password: pw)
        print("✅ IMAP login OK, \(ia.email) @ \(ia.host):\(ia.port)")
    } catch {
        errPrint("❌ IMAP verify failed: \(error)"); exit(1)
    }

case "permissions":
    // Read-only TCC snapshot for THIS binary's identity. Never prompts. Run as the
    // `alfos` helper (the cockpit does this via DisclaimedRun) to see the autonomous
    // identity's grants, running it from a terminal reports the terminal's instead.
    let results = PermissionBootstrap.status()
    print(jsonOut ? PermissionBootstrap.renderJSON(results) : PermissionBootstrap.renderText(results))

case "bootstrap-permissions":
    // Interactive one-shot: triggers a prompt for every scope the harness needs
    // (Apple Events for Mail/Calendar/Reminders/Contacts/Notes/Messages/Finder/System
    // Events + EventKit + Contacts), then reports. MUST run as the autonomous `alfos`
    // identity so the grants are the ones launchd reuses, the cockpit launches it
    // disclaimed (DisclaimedRun); launchd runs already are their own responsible
    // process. The grants then survive app updates (stable Developer ID identity).
    let results = PermissionBootstrap.probe()
    if jsonOut {
        print(PermissionBootstrap.renderJSON(results))
    } else {
        print("Autonomy permissions (identity: \(Bundle.main.bundleIdentifier ?? "alfos")):\n")
        print(PermissionBootstrap.renderText(results))
        let denied = results.filter { $0.granted == false }
        if !denied.isEmpty {
            errPrint("\n\(denied.count) scope(s) denied. Open System Settings → Privacy & Security to allow, then re-run.")
        }
    }

case "uninstall":
    let purge = popFlag("--purge")
    let assumeYes = popFlag("--yes")
    let home = FileManager.default.homeDirectoryForCurrentUser
    if !assumeYes {
        print("alfos uninstall will:")
        for line in Uninstaller.plan(home: home, purge: purge) { print("  - \(line)") }
        print("Proceed? [y/N] ", terminator: "")
        let answer = (readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        guard answer == "y" || answer == "yes" else { errPrint("Aborted."); exit(1) }
    }
    for line in Uninstaller.run(home: home, purge: purge).lines { print(line) }

case "auto-run":
    // Internal: the launchd ProgramArguments entry (and `runNow`'s detached spawn).
    // Executes ONE run of the named automation. Not for humans, use `auto.*` tools.
    guard let name = argv.first else { errPrint("usage: alfos auto-run <name>"); exit(1) }
    // `--force` (from cockpit "Run now") overrides the pause gate; launchd never
    // passes it, so a scheduled fire always respects a paused loop.
    let force = argv.dropFirst().contains("--force")
    exit(LooperRunner.runOnce(name: name, force: force))

case "auto-done":
    // Internal: the completion sentinel an automation's agent calls when finished.
    // Writes its exit code to $LOOPER_DONE; the supervisor reaps the session.
    guard let marker = ProcessInfo.processInfo.environment["LOOPER_DONE"], !marker.isEmpty else {
        errPrint("auto-done: not inside a looper run (LOOPER_DONE unset)"); exit(1)
    }
    let code = argv.first ?? "0"
    try? Data(code.utf8).write(to: URL(fileURLWithPath: marker))
    let run = ProcessInfo.processInfo.environment["LOOPER_RUN"] ?? "?"
    errPrint("auto-done: signalled completion (exit \(code)) for \(run)")

default:
    usage()
}
