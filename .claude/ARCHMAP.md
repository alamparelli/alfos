[ARCH v2 0.4.0] M=Model S=Service V=View VM=ViewModel DB=Database | >=depends ←=inherits []=variant

# ARCH|Alfos|Swift|SwiftUI/AppKit|GRDB/SQLite|macOS (Developer ID, non-MAS, open source)
═══════════════════════════════════════════════════
# Auditable OSAScript harness: AI agent drives native Mac apps, gated by autonomy posture + approval queue + hash-chained audit. Surfaces: CLI, MCP, app.

M: Tool[effect:read|create|destructive] HarnessConfig IMAPArchiveAccount
   AutonomyMode[panic|guarded|yolo] PolicyRule[allow|deny|ask] Effect
   Automation[agent|tool|script; unattendedBypass↔loop.json "dangerous"] AutomationDraft
   Schedule[interval|calendar|hours] AgentClient[claude|codex|agy|grok|vibe] FeedbackItem[question]
   AuditEntry MailAccounts.Info MailBody MailThread

S.harness: HarnessTools[registry: 66 Tools + AppleScript heredocs]
           HarnessRunner[run>ActionPolicy,AuditLog,PendingStore] OSAScript
           ActionPolicy[effect×mode×rules→allow/ask/deny] HowItWorks
           PendingDigest[SHA-256 of canonical args; PendingDigestDB first-seen, tamper check]
S.native: CalendarService RemindersService MessagesDB[chat.db ro]
          MailArchiveService>IMAPClient MailAccounts MailBody MailThread
          EventKitAccess[shared Cal+Rem gate] PhotoLibraryExport[PhotoKit ro]
S.autom: LooperEngine>LooperStore,LooperPlist,LooperLaunchd LooperRunner[runOnce]
         LooperClaudeArgs[claude flags, bypass only when unattendedBypass] LooperVibeArgs LooperReconcile
         LooperConnectivity LooperScreens LooperMigration[legacy launchd label → current] AutomationTools[auto.* tools]
S.feedback: AskService AskChannels[MailAskChannel|CockpitAskChannel] AskTools[ask.*]
S.infra: Keychain DataProtection PermissionBootstrap DisclaimedRun ConfigDir
         Timestamps GRDBQueue
         MCPConfigWriter[merge/remove server in knownClientConfigs: claude desktop, .claude.json, codex toml, gemini]
         Uninstaller[LaunchAgents + MCP wiring + CLI link; --purge deletes ~/alfos; never TCC/Keychain]

DB.facade: AlfosDB>{audit:AuditDB, rules:RulesDB, feedback:FeedbackDB, pendingDigests:PendingDigestDB} →GRDB/DatabaseQueue
DB.stores: AuditLog[shared] RuleStore[shared] FeedbackStore[shared] PendingStore[json]; AuditDB rows carry prev_hash+hash, verifyChain→AuditChainReport

@entry:
  CLI   AlfosCLI/main.swift[switch argv: run|tools|approvals|approve|reject|audit [--verify]|autonomy|rules|rule|imap-verify|permissions|bootstrap-permissions|uninstall|auto-run|auto-done]
  MCP   AlfosMCP/main.swift[stdio JSON-RPC; Tools.all→HarnessRunner actor=mcp]
  App   AlfosAppMain @main AlfosAppEntry[App]→CockpitView | AppDelegate[lifecycle,bootstrap,statusItem]

@state:
  CockpitModel[AlfosAppMain, ObservableObject: pending poll, autonomy, rules, questions, automations, imap]
  RuleStore.shared FeedbackStore.shared AuditLog.shared PendingStore  (all → alfos.sqlite / json)
  StatusIconState[autonomy·attention·working]

@schema:
  alfos.sqlite: audit(prev_hash,hash) | policy_rules | feedback | pending_digest   (pre-pivot tables left orphaned, GRDB-tolerated)
  config.json: HarnessConfig (autonomyMode, imapAccounts, notify*, askChannel/Cleanup, dailyMutationCap; legacy mode name decoded as guarded)
  Keychain: per-email IMAP app passwords | chat.db: external read-only (imessage.read)
  ~/alfos (ALFOS_HOME override)/automations/<name>/{loop.json,AGENT.md,JOURNAL.md} + .runtime/{logs,run,state}
  launchd: label prefix be.obsidian-it.alf.looper (LooperStore.launchdLabelPrefix), plists in launchAgentsDir (ALFOS_LAUNCH_AGENTS_DIR seam)

@gate (every action):
  HarnessRunner.run → ActionPolicy.evaluate(effect, mode, rules)
    deny-rule wins at every mode (even YOLO) · allow-rule auto-runs in Guarded (≤dailyMutationCap)
    else effect×slider → executed | queued(PendingStore) | denied   → AuditLog (hash chain)
  Panic: only reads run. Guarded (default): creates run, destructive waits. YOLO: all run, audit-only.
  Raising autonomy = human-only (cockpit); agent (CLI/MCP) may only LOWER it.
  Approve: CockpitModel.approve recomputes PendingDigest; mismatch with first-seen digest → refused + audited "tampered".

@nav:
  CockpitView[popup]→[CockpitQuestionCard|ApprovalCard|ApprovalDetail|CockpitAutomationsTab] · StatusIcon menu
  SettingsView→[GeneralPane|PolicyPane|AutomationsPane|ConnectPane|AppsPane|AuditPane|ArchivePane|DataPane|HelpPane|AboutPane]
  OnboardingView[first-run] · MCPClients[one-click client registration] · PermissionsSection
  InstallLocation[refuses wiring when translocated/DMG/Downloads; installCLISymlink → ~/.local/bin/alfos]
  SupportContact[alfos.ai/issues|docs] · UpdaterManager[Sparkle, appcast from GitHub Releases]

@actions:
  HarnessRunner.run|executeBuilt
  ActionPolicy.evaluate
  LooperEngine.add|edit|enable|disable|runNow|attach|syncAll|resyncIfRelocated|migrateLegacyLabels
  LooperRunner.runOnce[agent|tool|script via launchd]
  AskService.ask|answer|harvest|recordVerdict
  CockpitModel.approve|reject|setAutonomy|addRule|removeRule|answerQuestion|addImapAccount
  AuditDB.verifyChain  Uninstaller.run  InstallLocation.installCLISymlink
═══════════════════════════════════════════════════

# TARGETS (SwiftPM manifest for Core/CLI/MCP + Alfos.xcodeproj for the app, synchronized folder groups)
- AlfosCore (library): harness logic, native services, looper, feedback, DB. Linked by all 3 below.
- alfos (CLI): the OSAScript harness, `alfos run <tool>`; launchd automations + cockpit exec it.
- alfos-mcp (CLI): self-contained stdio MCP shim, same Tools, no socket/app.
- Alfos.app (AlfosApp): SwiftUI menu-bar cockpit; embeds alfos + alfos-mcp at Contents/Helpers/.

# SCRIPTS (scripts/)
- test.sh: only way to run tests (bare `swift test` fails to link Testing)
- release.sh: build, sign, notarize, DMG, then DRAFT GitHub Release (DMG + Sparkle zip + appcast.xml)
- install-local.sh: fast local Release install, no DMG/notarization · check-no-personal-data.sh: personal data guard (--self-test)
- verify-clean-clone.sh: fresh clone must build, test, bundle (tool count, usage descriptions)
- cleanup-dev.sh: kill stray xctest/lldb processes; make-icon.swift (icon)

# DEPENDENCIES
- GRDB 6.29: SQLite (audit/rules/feedback/pending_digest); Sparkle (app only); CryptoKit (digests, audit chain)
- EventKit (Calendar/Reminders), Network (IMAP TLS), Foundation+AppKit+SwiftUI
- Apple Events / AppleScript (osascript) for Mail/Notes/Contacts/Messages/Finder; TCC-gated
