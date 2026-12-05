import SwiftUI
import AppKit
import OSLog
import ServiceManagement
import UserNotifications
import AlfosCore

// Alfos is a menu-bar cockpit over the harness: the entry presents the approval
// queue, the audit trail and the automations, reading the shared ~/alfos home
// (the same directory the `alfos` CLI and the MCP shim write to; all three run
// non-sandboxed under the same Developer ID).
@main
struct AlfosAppEntry: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var cockpit = CockpitModel()

    var body: some Scene {
        MenuBarExtra {
            CockpitView(model: cockpit)
        } label: {
            // Also the app's always-alive view, so it carries the one-shot
            // first-launch onboarding present (openWindow isn't reachable from
            // the AppDelegate). The badge counts everything awaiting the human.
            MenuBarLabel(cockpit: cockpit)
        }
        .menuBarExtraStyle(.window)

        // Settings window (opened by the cockpit footer gear). A menu-bar
        // accessory app has no main window, so this is a dedicated Window scene;
        // the gear calls openWindow(id:) + NSApp.activate to bring it forward.
        Window("Alfos Settings", id: "settings") {
            SettingsView(model: cockpit)
        }
        .windowResizability(.contentSize)

        // First-run setup guide. Its own Window scene (no main window on a
        // menu-bar accessory app). Auto-presented once on first launch by
        // MenuBarLabel (the always-alive view); a DEBUG-only Settings button
        // reopens it for testing.
        Window("Welcome to Alfos", id: "onboarding") {
            OnboardingView(model: cockpit)
        }
        .windowResizability(.contentSize)

        // Approval detail: a real resizable window opened by the "Details" button
        // on an approval card, carrying the pending action's id. Keeps the
        // menu-bar card compact while giving verbose actions (full arg table,
        // long email body) room to be read comfortably. WindowGroup(for:) reuses
        // the window when the same id is opened again.
        WindowGroup("Approval", id: "approval-detail", for: String.self) { $pendingID in
            if let pendingID {
                ApprovalDetailView(pendingID: pendingID, model: cockpit)
            }
        }
        .windowResizability(.contentMinSize)
    }
}

/// The menu-bar status item: the auditable-eye icon plus a badge of everything
/// awaiting the human. It's the one view that's alive from launch (the Window
/// scenes are lazy), so it also fires the first-launch onboarding present:
/// `openWindow` can't be called from the AppDelegate. `openWindow(id:)` targets a
/// single-instance Window, so a re-render firing `onAppear` twice can't double-open.
private struct MenuBarLabel: View {
    @ObservedObject var cockpit: CockpitModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        StatusIconLabel(icon: cockpit.icon)
            .onAppear {
                guard !OnboardingState.completed else { return }
                openWindow(id: "onboarding")
                NSApp.activate(ignoringOtherApps: true)
            }
        if cockpit.attentionCount > 0 { Text("\(cockpit.attentionCount)") }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Menu-bar-only: no Dock icon, no main window. (Developer ID build,
        // the MAS ReceiptValidator gate was removed in the Phase 3 rip.)
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Reap any run a prior crash/restart left orphaned (leaked lock, orphan
        // tmux + idle client, stale lastRun), BEFORE the relocate re-sync below so
        // it sees accurate running state (a run orphaned by an app restart during teardown).
        LooperEngine.reconcileOrphans()
        // One-shot: move launchd agents from the pre-0.4.0 label prefix to the
        // current one (skips running loops, no-op under ALFOS_HOME test overrides).
        LooperEngine.migrateLegacyLabels()
        // The launchd plists bake in the absolute path to the embedded `alfos`
        // helper AND the runtime log location. If either moved (installed elsewhere,
        // or the 0.3.4 store relocation), repoint + reload every agent.
        LooperEngine.resyncIfRelocated()
        // The feedback harvester is internal plumbing the app owns: ensure it
        // exists, stays hidden (system), and points at this binary. Idempotent.
        LooperEngine.ensureSystemLoop(name: "ask-harvest", tool: "ask.harvest", everyMinutes: 10)
        // Start the Sparkle updater. Degrades gracefully in Debug (no
        // SUPublicEDKey), the app launches fine, the About button is disabled.
        _ = UpdaterManager.shared
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

// MARK: - Menu-bar cockpit
// NOTE: inlined here rather than its own file historically; AlfosApp is now a
// synchronized folder group, so this can be split out in a follow-up.

/// Drives the menu-bar cockpit: reads the shared pending-approvals queue + the
/// AlfosCore audit log, fires a user notification when a new action appears,
/// and resolves approvals by rebuilding + running the same `Tool` the CLI
/// queued.
@MainActor
final class CockpitModel: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published var pending: [PendingAction] = []
    @Published var audit: [AuditEntry] = []
    @Published var lastResult: String?

    /// Multi-state menu-bar icon (see StatusIcon.swift). State is derived, not
    /// stored: recomputed from pending/proposals/autonomy/busy on every load().
    let icon = StatusIconDriver()
    /// Number of harness executions in flight (approve, learning refresh,
    /// automation run), drives the icon's "working" spin. A counter, not a
    /// bool: overlapping executions must not cut the animation short.
    private var busyCount = 0 { didSet { updateIcon() } }

    private func beginBusy() { busyCount += 1 }
    private func endBusy() { busyCount -= 1 }

    private func updateIcon() {
        let autonomy: StatusIconState.Autonomy
        switch autonomyMode {
        case .panic: autonomy = .panic
        case .guarded: autonomy = .guarded
        case .yolo: autonomy = .yolo
        }
        let attention: StatusIconState.Attention
        if !pending.isEmpty {
            attention = .approval
        } else if lastResult?.hasPrefix("❌") == true || automationFailures > 0 {
            attention = .error
        } else if !pendingQuestions.isEmpty {
            attention = .proposal
        } else {
            attention = .none
        }
        // busyCount only covers in-process work (approve, learning refresh) and
        // the launch of an automation, `looper run` detaches and returns
        // immediately. The engine's run lock (Automation.running, re-read every
        // poll) is what keeps the ring spinning for the whole run.
        let working = busyCount > 0 || automations.contains(where: \.running)
        icon.state = StatusIconState(autonomy: autonomy, attention: attention, working: working)
    }

    private let store = PendingStore()      // ~/Library/Application Support/alfos/pending
    /// First-seen digests of queued approvals (integrity check at approval time).
    private let db = try? AlfosDB()
    private var timer: Timer?
    private var knownIDs: Set<String> = []
    /// Notification throttle memory: the last time we alerted the user, and the
    /// quiet window after it. A burst of fresh actions (or rapid arrivals across
    /// poll ticks) thus produces ONE sound+banner, not one per item.
    private var lastNotifiedAt: Date?
    private let notificationWindow: TimeInterval = 60

    var pendingCount: Int { pending.count }

    /// Everything awaiting the human in the menu bar: queued actions + pending
    /// operator questions. Drives the menu-bar badge.
    var attentionCount: Int { pending.count + pendingQuestions.count }

    /// Settings-window reads. `db` is private, so these live on the model.
    var auditCount: Int { AuditLog.shared.count() }
    func purgeAudit(olderThanDays days: Int) {
        AuditLog.shared.purge(olderThanDays: days)
        refresh()
    }

    @Published var autonomyMode: AutonomyMode = HarnessConfig.load().autonomyMode
    /// The cockpit is the trusted human surface, the ONLY place autonomy may be
    /// RAISED (the CLI/MCP can only lower it). Every change is audited so the
    /// trail records exactly when a human relaxed or re-engaged the guardrails.
    func setAutonomy(_ mode: AutonomyMode) {
        autonomyMode = mode
        var c = HarnessConfig.load(); c.autonomyMode = mode; c.save()
        AuditLog.shared.log(actor: "cockpit", action: "set_autonomy",
                            details: ["mode": mode.rawValue], outcome: "executed", reason: "human_toggle")
        updateIcon()    // the iris opening mirrors the mode, react now, not on the next poll
    }

    // MARK: Policy rules
    // The cockpit is the human surface, so unlike the CLI it may create ALLOW
    // rules (the agent can only add deny). Every mutation is audited.
    @Published var rules: [PolicyRule] = RuleStore.shared.all()

    func reloadRules() { rules = RuleStore.shared.all() }

    func addRule(_ r: PolicyRule) {
        RuleStore.shared.upsert(r)
        AuditLog.shared.log(actor: "cockpit", action: "rule_add",
                            details: ["id": r.id, "tool": r.toolPattern, "decision": r.decision.rawValue],
                            outcome: "executed", reason: "human")
        reloadRules()
    }

    func setRuleEnabled(_ r: PolicyRule, _ on: Bool) {
        RuleStore.shared.setEnabled(id: r.id, on)
        AuditLog.shared.log(actor: "cockpit", action: on ? "rule_enable" : "rule_disable",
                            details: ["id": r.id], outcome: "executed", reason: "human")
        reloadRules()
    }

    func removeRule(_ r: PolicyRule) {
        RuleStore.shared.remove(id: r.id)
        AuditLog.shared.log(actor: "cockpit", action: "rule_remove",
                            details: ["id": r.id, "decision": r.decision.rawValue],
                            outcome: "executed", reason: "human")
        reloadRules()
    }

    // MARK: Operator feedback, pending questions (cockpit channel)
    // The `ask` tool's cockpit channel writes a question row; the human answers it
    // here (the alternative to replying by mail/iMessage). The answer flows to the
    // asking loop's next run via the same FeedbackStore injection seam.
    @Published var pendingQuestions: [FeedbackItem] = FeedbackStore.shared.openQuestions(channel: "cockpit")

    func reloadQuestions() {
        pendingQuestions = FeedbackStore.shared.openQuestions(channel: "cockpit")
        updateIcon()
    }

    func answerQuestion(_ q: FeedbackItem, text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        _ = AskService.shared.answer(id: q.id, text: t)
        AuditLog.shared.log(actor: "cockpit", action: "ask_answer",
                            details: ["id": q.id, "answer": String(t.prefix(120))],
                            outcome: "executed", reason: "human")
        reloadQuestions()
    }

    // MARK: Automations (looper engine)
    // The cockpit is an OBSERVER + REMOTE over the independent looper engine
    // (bash CLI + launchd): reads are direct file reads of its store, every
    // mutation shells out to the `looper` CLI. No policy, no audit here, the
    // engine executes regardless of the cockpit; a `tool` automation re-enters
    // the policy at RUN time like any other `alfos run`.
    @Published var automations: [Automation] = []

    /// Enabled automations whose last run failed, drives the tab's alert dot.
    var automationFailures: Int {
        automations.filter { $0.enabled && $0.lastRunOK == false }.count
    }

    func reloadAutomations() {
        // System loops (e.g. the feedback ask-harvest) are internal plumbing -
        // hidden from the cockpit + Settings lists and the failure dot. They still
        // run via launchd and surface in `auto.list`; a failure pings the owner
        // through the loop's own notifyOnFail, not a confusing UI item.
        let fresh = LooperEngine.list().filter { !$0.isSystem }
        if fresh != automations { automations = fresh }
    }

    func runAutomation(_ a: Automation) {
        lastResult = "▶ \(a.name) - started"
        beginBusy()
        Task.detached {
            do { try LooperEngine.runNow(a.name) } catch {
                await MainActor.run { self.lastResult = "❌ \(a.name) - \(error)" }
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
            await MainActor.run { self.endBusy(); self.refresh() }
        }
    }

    func setAutomationEnabled(_ a: Automation, _ on: Bool) {
        // Enabling loads a launchd agent that embeds this app's path.
        if on && InstallLocation.refusesWiring {
            lastResult = InstallLocation.moveFirstMessage
            return
        }
        Task.detached {
            do { try LooperEngine.setEnabled(a.name, on) } catch {
                await MainActor.run { self.lastResult = "❌ \(a.name) - \(error)" }
            }
            await MainActor.run { self.refresh() }
        }
    }

    func openAutomationLog(_ a: Automation) {
        let url = LooperEngine.logURL(a.name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            lastResult = "no log yet for '\(a.name)'"
            return
        }
        NSWorkspace.shared.open(url)
    }

    /// Open the live headless run in a foreground Terminal window (`looper attach`).
    func attachAutomation(_ a: Automation) {
        lastResult = "↗ \(a.name) - opening in Terminal"
        Task.detached {
            do { try LooperEngine.attach(a.name) }
            catch { await MainActor.run { self.lastResult = "❌ \(a.name) - \(error)" } }
        }
    }

    /// Interrupt the currently running run (≠ pause/disable of scheduling).
    func stopAutomation(_ a: Automation) {
        lastResult = "■ \(a.name) - stopping"
        Task.detached {
            do { try LooperEngine.stop(a.name) }
            catch { await MainActor.run { self.lastResult = "❌ \(a.name) - \(error)" } }
            try? await Task.sleep(nanoseconds: 800_000_000)
            await MainActor.run { self.refresh() }
        }
    }

    func removeAutomation(_ a: Automation) {
        Task.detached {
            do { try LooperEngine.remove(a.name) } catch {
                await MainActor.run { self.lastResult = "❌ \(a.name) - \(error)" }
            }
            await MainActor.run { self.refresh() }
        }
    }

    /// Create / update from the Settings editor. Throws so the sheet can show
    /// the engine's own error message.
    func saveAutomation(_ draft: AutomationDraft, isNew: Bool) throws {
        guard !InstallLocation.refusesWiring else {
            lastResult = InstallLocation.moveFirstMessage
            throw InstallLocation.Refusal()
        }
        if isNew { try LooperEngine.add(draft) } else { try LooperEngine.edit(draft) }
        refresh()
    }

    /// The engine root shown/edited in Settings ("" = default ~/.looper).
    @Published var looperHome: String = HarnessConfig.load().looperHome ?? ""

    func setLooperHome(_ path: String?) {
        var c = HarnessConfig.load()
        c.looperHome = (path?.isEmpty ?? true) ? nil : path
        c.save()
        looperHome = c.looperHome ?? ""
        refresh()
    }

    /// Terminal app used by the "Open live run" button ("" = Terminal default).
    @Published var terminalApp: String = HarnessConfig.load().terminalApp ?? ""

    func setTerminalApp(_ nameOrPath: String?) {
        var c = HarnessConfig.load()
        c.terminalApp = (nameOrPath?.isEmpty ?? true) ? nil : nameOrPath
        c.save()
        terminalApp = c.terminalApp ?? ""
    }

    // MARK: Notification targets
    // Where the autonomous *.notify tools (mail.notify / imessage.notify) push.
    // They can ONLY reach these owner-configured destinations, which is what
    // keeps them low-stakes (effect=create, no approval queue).

    /// Owner email target for `mail.notify`.
    @Published var notifyEmail: String = HarnessConfig.load().notifyEmail

    /// Owner iMessage handle for `imessage.notify` ("" = tool inert).
    @Published var notifyIMessageHandle: String = HarnessConfig.load().notifyIMessageHandle ?? ""

    func setNotifyEmail(_ address: String) {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        var c = HarnessConfig.load()
        // Empty = mail.notify is inert (mirrors the iMessage handle). We never
        // fall back to a built-in address: a shipped build must not silently
        // notify someone else's inbox.
        c.notifyEmail = a
        c.save()
        notifyEmail = c.notifyEmail
    }

    func setNotifyIMessageHandle(_ handle: String) {
        let h = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        var c = HarnessConfig.load()
        c.notifyIMessageHandle = h.isEmpty ? nil : h
        c.save()
        notifyIMessageHandle = c.notifyIMessageHandle ?? ""
    }

    /// Default channel an `ask` uses when the caller passes no `channel=`, the
    /// human's standing preference (the LLM can still override per call).
    @Published var askChannel: String = HarnessConfig.load().askChannel

    func setAskChannel(_ id: String) {
        var c = HarnessConfig.load()
        c.askChannel = AskChannels.ids.contains(id) ? id : AskChannels.defaultId
        c.save()
        askChannel = c.askChannel
    }

    /// What `ask.harvest` does with a mail question's `[alfos#…]` thread once the
    /// reply is captured: archive (default) | delete | off.
    @Published var askCleanup: String = HarnessConfig.load().askCleanup

    func setAskCleanup(_ mode: String) {
        var c = HarnessConfig.load()
        c.askCleanup = ["archive", "delete", "off"].contains(mode) ? mode : "archive"
        c.save()
        askCleanup = c.askCleanup
    }

    // MARK: Launch at login
    // The cockpit replaces the old Looper menu-bar app as the always-on
    // surface: approvals + automations both need it visible at login.
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            launchAtLogin = SMAppService.mainApp.status == .enabled
        } catch {
            lastResult = "❌ launch at login - \(error.localizedDescription)"
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    // MARK: Archive (IMAP) accounts
    // Settings → Archive binds to these. The View must never touch Keychain or
    // config.json directly (MVVM): every read/write goes through the model, and
    // `load()` keeps `imapAccounts` in sync with external writes (e.g. the CLI
    // adding an account).
    @Published var imapAccounts: [IMAPArchiveAccount] = HarnessConfig.load().imapAccounts

    func hasArchiveKey(for email: String) -> Bool { Keychain.hasPassword(account: email) }

    /// Gmail accounts discovered in Mail.app (Settings → Archive). Gmail can only
    /// be archived over IMAP, so each needs an app password, this lets the pane
    /// show which ones are set up and which still need one, instead of the user
    /// guessing. Loaded off the main thread (osascript) on appear.
    @Published var gmailAccounts: [MailAccounts.Info] = []

    func discoverGmailAccounts() {
        Task.detached {
            let found = MailAccounts.gmail()
            await MainActor.run { if found != self.gmailAccounts { self.gmailAccounts = found } }
        }
    }

    /// Add (or replace) a Gmail/IMAP archive account: app password → Keychain,
    /// account upserted in the shared config, audited. Throws on Keychain failure.
    func addImapAccount(mailAccountName: String, email: String, password: String) throws {
        try Keychain.setPassword(password, account: email)
        var cfg = HarnessConfig.load()
        cfg.imapAccounts.removeAll { $0.email == email }
        cfg.imapAccounts.append(IMAPArchiveAccount(mailAccountName: mailAccountName, email: email))
        cfg.save()
        imapAccounts = cfg.imapAccounts
        AuditLog.shared.log(actor: "cockpit", action: "add_imap_account",
                            details: ["email": email, "mailAccountName": mailAccountName],
                            outcome: "executed", reason: "human")
    }

    /// Remove an archive account: drop its Keychain secret + config entry, audited.
    func removeImapAccount(_ acc: IMAPArchiveAccount) {
        Keychain.deletePassword(account: acc.email)
        var cfg = HarnessConfig.load()
        cfg.imapAccounts.removeAll { $0.email == acc.email }
        cfg.save()
        imapAccounts = cfg.imapAccounts
        AuditLog.shared.log(actor: "cockpit", action: "remove_imap_account",
                            details: ["email": acc.email], outcome: "executed", reason: "human")
    }

    override init() {
        super.init()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        registerNotificationCategory()
        load(initial: true)
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.load(initial: false) }
        }
    }

    /// Approve / Reject actions shown inline on a single-action notification, so
    /// the user can resolve it without opening the app.
    private func registerNotificationCategory() {
        let approve = UNNotificationAction(identifier: "APPROVE", title: "Approve", options: [])
        let reject = UNNotificationAction(identifier: "REJECT", title: "Reject", options: [.destructive])
        let category = UNNotificationCategory(identifier: "ALFOS_APPROVAL",
                                              actions: [approve, reject],
                                              intentIdentifiers: [], options: [])
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    func refresh() { load(initial: false) }

    private func load(initial: Bool) {
        let items = store.list()
        // First read wins: pin what each queued entry looked like when first seen.
        for p in items {
            db?.pendingDigests.recordIfAbsent(id: p.id, tool: p.tool, digest: PendingDigest.digest(of: p.args))
        }
        let fresh = items.filter { !knownIDs.contains($0.id) }
        pending = items
        audit = AuditLog.shared.recent(limit: 25)
        // Reflect external config changes (agent disabling YOLO, CLI adding an
        // IMAP account) so the UI is always truthful. Guard each assignment to
        // avoid 3s re-render churn.
        let cfg = HarnessConfig.load()
        if cfg.autonomyMode != autonomyMode { autonomyMode = cfg.autonomyMode }
        if cfg.imapAccounts != imapAccounts { imapAccounts = cfg.imapAccounts }
        let freshRules = RuleStore.shared.all()
        if freshRules != rules { rules = freshRules }
        let freshQuestions = FeedbackStore.shared.openQuestions(channel: "cockpit")
        if freshQuestions != pendingQuestions { pendingQuestions = freshQuestions }
        reloadAutomations()
        knownIDs = Set(items.map(\.id))
        NSApp.dockTile.badgeLabel = items.isEmpty ? nil : "\(items.count)"
        updateIcon()
        if !initial && !fresh.isEmpty { notifyFresh(fresh, totalPending: items.count) }
    }

    /// Notify about newly-queued actions WITHOUT spamming one per item. A single
    /// isolated action gets an actionable Approve/Reject notification; anything
    /// arriving as part of a queue collapses into ONE summary (stable id, so a
    /// burst just updates it instead of stacking a dozen alerts).
    private func notifyFresh(_ fresh: [PendingAction], totalPending: Int) {
        // Throttle: if we alerted within the quiet window, stay fully silent
        // (no sound, no re-banner). The new items are already on the cards; the
        // user just isn't pinged again. Without this, a burst re-fires the
        // summary every poll tick and replays the sound each time.
        let now = Date()
        if let last = lastNotifiedAt, now.timeIntervalSince(last) < notificationWindow { return }
        lastNotifiedAt = now

        let center = UNUserNotificationCenter.current()
        if fresh.count == 1, totalPending == 1, let p = fresh.first {
            let content = UNMutableNotificationContent()
            content.title = "Approve \(p.tool)?"
            content.body = p.derivedPreview ?? p.derivedSummary
            content.sound = .default
            content.categoryIdentifier = "ALFOS_APPROVAL"
            content.userInfo = ["pendingID": p.id]
            center.add(UNNotificationRequest(identifier: "alfos-action-\(p.id)", content: content, trigger: nil))
        } else {
            // Collapse the burst: replace the single summary each time.
            center.removeDeliveredNotifications(withIdentifiers: ["alfos-summary"])
            let content = UNMutableNotificationContent()
            content.title = "\(totalPending) actions to approve"
            content.body = "Open Alfos to review the queue."
            content.sound = .default
            center.add(UNNotificationRequest(identifier: "alfos-summary", content: content, trigger: nil))
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Show the alert even when Alfos is the active app.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    /// Handle the inline Approve / Reject buttons (and taps) without opening the app.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let actionID = response.actionIdentifier
        let pendingID = response.notification.request.content.userInfo["pendingID"] as? String
        Task { @MainActor in
            self.handleNotificationAction(actionID, pendingID: pendingID)
            completionHandler()
        }
    }

    private func handleNotificationAction(_ actionID: String, pendingID: String?) {
        // The action may already be gone (resolved elsewhere), re-read the store.
        switch actionID {
        case "APPROVE":
            if let id = pendingID, let p = store.get(id) { approve(p) }
        case "REJECT":
            if let id = pendingID, let p = store.get(id) { reject(p, reason: "rejected from notification") }
        default:
            NSApp.activate(ignoringOtherApps: true)   // tap → bring the cockpit forward
        }
    }

    func approve(_ p: PendingAction) {
        // Integrity: the args must still match what the cockpit first saw. An
        // entry never seen by refresh() (e.g. straight from a notification) has
        // no digest yet: record it now and proceed (documented limit).
        let current = PendingDigest.digest(of: p.args)
        if let seen = db?.pendingDigests.digest(for: p.id) {
            if seen != current {
                logAudit(action: p.tool, outcome: "denied", reason: "tampered", details: p.args)
                store.remove(p.id)
                db?.pendingDigests.remove(id: p.id)
                lastResult = "refused: the queued action changed after it was first shown"
                refresh()
                return
            }
        } else {
            db?.pendingDigests.recordIfAbsent(id: p.id, tool: p.tool, digest: current)
        }
        guard let tool = Tools.find(p.tool) else { lastResult = "unknown tool: \(p.tool)"; return }
        // Validate before optimistically clearing the card.
        do { _ = try tool.build(p.args) } catch { lastResult = "❌ \(error)"; return }
        // Execute OFF the main thread so a large delete (hundreds of messages)
        // never freezes the menu bar. Optimistically clear the card + show
        // "running"; the result lands when the action completes, and the action
        // is re-queued if it fails. The shared runner handles native tools
        // (EventKit) and stdout transforms identically to the CLI.
        lastResult = "⏳ \(p.tool) - running..."
        store.remove(p.id)
        db?.pendingDigests.remove(id: p.id)
        beginBusy()
        refresh()
        Task.detached {
            guard let tool = Tools.find(p.tool) else {
                await MainActor.run { self.endBusy() }
                return
            }
            let r = HarnessRunner.executeBuilt(tool, args: p.args)
            await MainActor.run {
                self.endBusy()
                // Record the result alongside the args so the Audit tab shows what
                // the approved action actually did, not just its inputs.
                let details = r.ok
                    ? p.args.merging(["result": HarnessRunner.auditPreview(r.output)]) { _, new in new }
                    : p.args
                self.logAudit(action: p.tool, outcome: r.ok ? "executed" : "error",
                              reason: r.ok ? "approved" : r.error, details: details)
                self.lastResult = r.ok ? "✅ \(p.tool) - \(r.output)" : "❌ \(p.tool) - \(r.error)"
                if !r.ok { try? self.store.add(p) }
                self.refresh()
            }
        }
    }

    func reject(_ p: PendingAction, reason: String) {
        let r = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        logAudit(action: p.tool, outcome: "rejected", reason: r.isEmpty ? "user_rejected" : r, details: p.args)
        store.remove(p.id)
        db?.pendingDigests.remove(id: p.id)
        // The reject is the highest-signal verdict: a "no" the loops should learn
        // from. Until now it died in the audit log; feed it into the loop prompt.
        let scope = [p.args["from"], p.args["account"]].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        let detail = scope.isEmpty ? "" : " (\(scope))"
        AskService.shared.recordVerdict("refus de \(p.tool)\(detail)" + (r.isEmpty ? "" : " : \(r)"))
        lastResult = "🚫 rejected \(p.tool)"
        refresh()
    }

    private func logAudit(action: String, outcome: String, reason: String?, details: [String: String]) {
        AuditLog.shared.log(actor: "cockpit", action: action, details: details, outcome: outcome, reason: reason)
    }
}
