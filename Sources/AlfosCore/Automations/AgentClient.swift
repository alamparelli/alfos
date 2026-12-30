import Foundation

/// Descriptor for one agent CLI the looper can drive. The catalog below is the
/// SINGLE source of truth: the editor form, the `auto.add`/`auto.edit` validation,
/// and `LooperRunner.clientCmd` all key off `id`. Adding a new CLI = append one
/// `AgentClient` here (plus its arg-building branch in `LooperRunner.clientCmd`);
/// the UI form rebuilds itself with no further changes.
public struct AgentClient: Identifiable, Sendable, Equatable {
    /// Stored verbatim in the loop JSON `client` field.
    public let id: String
    /// Label shown in the picker.
    public let display: String
    /// Non-empty → the editor offers a fixed Model picker over these ids.
    /// Empty → the editor offers a free-text model field (provider-specific id).
    public let modelOptions: [String]
    /// Placeholder for the free-text model field (only used when modelOptions is empty).
    public let modelPlaceholder: String
    /// Whether this CLI takes a reasoning level (`--effort` for Claude Code,
    /// `--thinking` for Vibe).
    public let supportsEffort: Bool
    /// Pre-selected model when the user switches to this client (nil = client default).
    public let defaultModel: String?
    /// Whether a detached (headless) run of this client renders live in the tmux
    /// pane, so the cockpit offers "Open live run". Claude, Codex and Grok all run
    /// interactive TUIs that render; Antigravity's reliable `--print` mode and
    /// `vibe -p` are silent, so they do not.
    public let supportsLiveView: Bool

    public init(id: String, display: String, modelOptions: [String],
                modelPlaceholder: String, supportsEffort: Bool, defaultModel: String?,
                supportsLiveView: Bool = true) {
        self.id = id
        self.display = display
        self.modelOptions = modelOptions
        self.modelPlaceholder = modelPlaceholder
        self.supportsEffort = supportsEffort
        self.defaultModel = defaultModel
        self.supportsLiveView = supportsLiveView
    }
}

public enum AgentClients {
    public static let all: [AgentClient] = [
        AgentClient(id: "claude", display: "Claude Code",
                    // Aliases, not pinned ids: the `claude` CLI resolves "sonnet"/"opus"/
                    // "haiku" to whatever the latest model is, so this never needs a
                    // manual bump.
                    modelOptions: ["sonnet", "opus", "haiku"],
                    modelPlaceholder: "", supportsEffort: true,
                    defaultModel: "sonnet"),
        AgentClient(id: "codex", display: "Codex",
                    modelOptions: [], modelPlaceholder: "gpt-5-codex (blank = client default)",
                    supportsEffort: false, defaultModel: nil),
        AgentClient(id: "agy", display: "Antigravity",
                    modelOptions: [], modelPlaceholder: "Gemini 3.1 Pro (High) - blank = client default",
                    supportsEffort: false, defaultModel: nil, supportsLiveView: false),
        AgentClient(id: "grok", display: "Grok",
                    modelOptions: [], modelPlaceholder: "grok-4 (blank = client default)",
                    supportsEffort: false, defaultModel: nil),
        AgentClient(id: "vibe", display: "Mistral Vibe",
                    modelOptions: [], modelPlaceholder: "mistral-large-4-0 (blank = client default)",
                    supportsEffort: true, defaultModel: nil, supportsLiveView: false),
    ]

    /// Known client ids, in display order.
    public static var ids: [String] { all.map(\.id) }

    /// Descriptor for `id`, falling back to the first (claude) for unknown ids
    /// so legacy/hand-edited loops still render.
    public static func find(_ id: String) -> AgentClient {
        all.first { $0.id == id } ?? all[0]
    }
}
