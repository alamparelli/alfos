import Foundation

/// IMAP archive account (NON-secret config). Gmail can't be archived through
/// Mail.app's AppleScript layer, a scripted `move`/`delete` never removes the
/// `\Inbox` label server-side (empirically verified). So for Gmail accounts the
/// harness archives over IMAP directly: it `UID MOVE`s the message out of INBOX
/// into All Mail (which is how Gmail drops the `\Inbox` label). The app password
/// lives in the Keychain (see `Keychain`), keyed by `email`, it is NEVER stored
/// here or in `config.json`.
public struct IMAPArchiveAccount: Codable, Sendable, Identifiable, Equatable {
    /// Mail.app account display name, links this credential to the osascript
    /// world (mail.headers/mail.move target accounts by this name).
    public var mailAccountName: String
    /// IMAP login + Keychain key.
    public var email: String
    /// IMAP host. Gmail / Google Workspace = imap.gmail.com.
    public var host: String
    /// IMAP TLS port (993).
    public var port: Int

    public var id: String { email }

    public init(mailAccountName: String, email: String, host: String = "imap.gmail.com", port: Int = 993) {
        self.mailAccountName = mailAccountName
        self.email = email
        self.host = host
        self.port = port
    }
}

/// Small shared config for the harness, persisted at
/// `~/Library/Application Support/alfos/config.json`. Read by both the CLI and
/// the menu-bar cockpit (both non-sandboxed Developer ID → same dir).
public struct HarnessConfig: Codable, Sendable {
    /// How much autonomy the agent has, the global default the policy applies
    /// (see `AutonomyMode` / `ActionPolicy`). Replaces the old `yoloMode` bool.
    /// Default `.guarded`: low-stakes creations run, destructive actions wait.
    public var autonomyMode: AutonomyMode

    /// Gmail (and other IMAP) accounts the user opted into archiving over IMAP.
    /// Empty by default, the no-credential posture holds until the user adds one
    /// in Settings. Secrets are in the Keychain, not here.
    public var imapAccounts: [IMAPArchiveAccount]

    /// Daily ceiling on actions auto-approved by an allow-rule (A.2). Past it,
    /// rule-allowed actions fall back to the approval queue, a brake against a
    /// runaway loop. Slider-default autos and reads are not counted.
    public var dailyMutationCap: Int

    /// Root of the looper automations engine (loops/logs/run/state). `nil` =
    /// the engine default `~/.looper`. Set in Settings → Automations; passed to
    /// the `looper` CLI as `LOOPER_HOME` so every surface reads the same store.
    public var looperHome: String?

    /// Terminal application used to open a LIVE background run in the foreground
    /// (the "Open live run" cockpit button → `looper attach`). An app name
    /// ("Terminal", "iTerm") or a full `.app` path the user picked from
    /// /Applications. `nil`/empty = the system default (Terminal.app).
    public var terminalApp: String?

    /// Owner email target for `mail.notify`. The notify tools can ONLY reach the
    /// owner's own configured destinations, which is what makes them low-stakes
    /// (`effect: .create`, no approval). Defaults to the build-time owner address
    /// so existing behaviour is unchanged until the user edits it in Settings.
    public var notifyEmail: String

    /// Owner iMessage handle (phone in international form, e.g. `+324…`, or an
    /// Apple-ID email) target for `imessage.notify`. `nil`/empty = the tool is
    /// inert and errors with a clear message until a handle is set in Settings.
    public var notifyIMessageHandle: String?

    /// Default channel an `ask` uses when the caller doesn't pass `channel=`
    /// (`mail` | `message` | `cockpit`). The LLM can always override per call;
    /// this is the human's standing preference. Defaults to `mail` (the natural
    /// channel: Alfos already syncs the inbox, so the reply closes the loop).
    public var askChannel: String

    /// What `ask.harvest` does with a mail question's thread once the reply is
    /// captured, so `[alfos#…]` control mails don't pile up:
    ///   `archive` (default) → remove the INBOX copies (Gmail: \Inbox dropped over
    ///                          IMAP; reversible, the mail stays in All Mail),
    ///   `delete`            → move them to Trash,
    ///   `off`               → leave them. Scoped to the unique tag + owner, so it
    /// only ever touches Alfos's own control thread.
    public var askCleanup: String

    public init(autonomyMode: AutonomyMode = .guarded,
                imapAccounts: [IMAPArchiveAccount] = [],
                dailyMutationCap: Int = 100,
                looperHome: String? = nil,
                terminalApp: String? = nil,
                notifyEmail: String = "",
                notifyIMessageHandle: String? = nil,
                askChannel: String = "mail",
                askCleanup: String = "archive") {
        self.autonomyMode = autonomyMode
        self.imapAccounts = imapAccounts
        self.dailyMutationCap = dailyMutationCap
        self.looperHome = looperHome
        self.terminalApp = terminalApp
        self.notifyEmail = notifyEmail
        self.notifyIMessageHandle = notifyIMessageHandle
        self.askChannel = askChannel
        self.askCleanup = askCleanup
    }

    // Backward-compatible decoding. A newer config.json has `autonomyMode`; an
    // older one has only the `yoloMode` bool, migrate it: true → .yolo,
    // false → .guarded (preserves the prior UX: creations auto, destructive
    // gated). Encoding stays synthesized off `CodingKeys` (writes `autonomyMode`
    // + `imapAccounts`, drops the legacy `yoloMode`). The legacy key lives in its
    // own enum so it never enters synthesized `encode(to:)`.
    private enum CodingKeys: String, CodingKey { case autonomyMode, imapAccounts, dailyMutationCap, looperHome, terminalApp, notifyEmail, notifyIMessageHandle, askChannel, askCleanup }
    private enum LegacyKeys: String, CodingKey { case yoloMode }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let raw = try? c.decodeIfPresent(String.self, forKey: .autonomyMode),
           let mode = AutonomyMode(rawValue: raw == "copilote" ? "guarded" : raw) { // legacy name, pre-0.4.0
            self.autonomyMode = mode
        } else if let legacy = try? decoder.container(keyedBy: LegacyKeys.self),
                  let legacyYolo = try? legacy.decodeIfPresent(Bool.self, forKey: .yoloMode) {
            self.autonomyMode = legacyYolo ? .yolo : .guarded
        } else {
            self.autonomyMode = .guarded
        }
        self.imapAccounts = (try? c.decodeIfPresent([IMAPArchiveAccount].self, forKey: .imapAccounts)) ?? []
        self.dailyMutationCap = (try? c.decodeIfPresent(Int.self, forKey: .dailyMutationCap)) ?? 100
        self.looperHome = (try? c.decodeIfPresent(String.self, forKey: .looperHome)) ?? nil
        self.terminalApp = (try? c.decodeIfPresent(String.self, forKey: .terminalApp)) ?? nil
        self.notifyEmail = (try? c.decodeIfPresent(String.self, forKey: .notifyEmail)) ?? ""
        self.notifyIMessageHandle = (try? c.decodeIfPresent(String.self, forKey: .notifyIMessageHandle)) ?? nil
        self.askChannel = (try? c.decodeIfPresent(String.self, forKey: .askChannel)) ?? "mail"
        self.askCleanup = (try? c.decodeIfPresent(String.self, forKey: .askCleanup)) ?? "archive"
    }

    /// Outcome of an agent-initiated autonomy change request.
    public enum AutonomyChange: Sendable { case applied, refusedHumanOnly }

    /// Policy: an agent may only LOWER its autonomy (move the slider left), it
    /// can re-engage guardrails but never relax them. Raising autonomy (Guarded,
    /// YOLO) is a **human-only** decision, made in the cockpit. Agent-facing
    /// surfaces (the `alfos` CLI, the MCP shim) call this; it returns
    /// `.refusedHumanOnly` (and changes nothing) on an attempted increase,
    /// `.applied` after a lowering (or a no-op set to the same mode).
    public mutating func requestAutonomyFromAgent(_ mode: AutonomyMode) -> AutonomyChange {
        guard mode.rank <= autonomyMode.rank else { return .refusedHumanOnly }
        autonomyMode = mode
        return .applied
    }

    private static var fileURL: URL {
        ConfigDir.url.appendingPathComponent("config.json")
    }

    public static func load() -> HarnessConfig {
        guard let d = try? Data(contentsOf: fileURL),
              let c = try? JSONDecoder().decode(HarnessConfig.self, from: d) else {
            return HarnessConfig()
        }
        return c
    }

    public func save() {
        let dir = Self.fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: Self.fileURL)
    }
}
