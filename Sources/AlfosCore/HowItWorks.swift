import Foundation

/// On-demand operating manual for the LLM driving the harness. Exposed as a
/// normal read-only tool (so EVERY MCP client surfaces it, claude / codex /
/// gemini), NOT injected into every session's context. The driving model calls
/// `how_it_works` when it needs the policy model, effect classes, the
/// approval-queue invariant, the tool catalog, or the looper completion
/// contract. The text is the bundled `Resources/llm-guide.md`, single source of
/// truth, ships inside the binary.
extension Tools {

    public static let howItWorks = Tool(
        id: "how_it_works",
        summary: "Read the Alfos operating manual: the policy model (autonomy slider + rules), effect classes, the human-only approval queue, the tool catalog by domain, and the scheduled-automation completion contract. Call this once before acting if you're unsure how Alfos gates your actions.",
        effect: .read,
        build: { _ in ("", []) },
        nativeRun: { _ in llmGuide }
    )

    /// Contents of the bundled LLM guide, or a terse fallback if the resource is
    /// somehow missing (keeps the tool from throwing).
    static var llmGuide: String {
        guard let url = Bundle.module.url(forResource: "llm-guide", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return "Alfos: you propose, the human approves. Effects are read / create / destructive; destructive actions queue for human approval below YOLO mode. You cannot approve your own actions. Call read-only tools to ground yourself before mutating."
        }
        return text
    }
}

/// The two bundled help documents, single source of truth. `llm` is served by the
/// `how_it_works` MCP tool; `user` is rendered in the cockpit's Settings → Help.
public enum AlfosGuides {
    public static var llm: String { Tools.llmGuide }

    /// Seeded into the MCP `initialize` result's `instructions` field so EVERY
    /// MCP-connected session (interactive client AND looper agent) learns the
    /// approval model at connect, instead of only if it thinks to call
    /// `how_it_works` (the MCP initialize.instructions field was empty). Deliberately short, it is prepended to the driving
    /// model's context every session; the full manual stays in `how_it_works`.
    public static let mcpInstructions = """
    Alfos gates every action you take on this Mac. You propose, the human disposes: you hold no approval authority and cannot approve your own actions. Effects: `read` runs immediately, `create` is reversible and runs immediately, `destructive` queues for human approval unless the autonomy slider is at YOLO. You can only lower the slider (Panic < Guarded < YOLO), never raise it, and a human deny-rule blocks an action even at YOLO. Never report a queued action as done. Call the `how_it_works` tool for the full policy model, the tool catalog by domain, and the scheduled-automation completion contract.
    """

    public static var user: String {
        guard let url = Bundle.module.url(forResource: "user-guide", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return "Alfos is an auditable agent for your Mac. You set the autonomy level (Panic / Guarded / YOLO) on the Policy tab; risky actions wait for your approval in the menu-bar cockpit. The assistant can never approve its own actions."
        }
        return text
    }
}
