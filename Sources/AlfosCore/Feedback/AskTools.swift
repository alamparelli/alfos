import Foundation

// The agent + human surface over the operator-feedback loop (the "boucle
// descendante"). Exposed like every other harness tool (CLI `alfos run ask …`
// + MCP `ask_…`). An automation ASKS the owner and reads answers back; the human
// gives standing directives. All of it converges on one `FeedbackStore` and is
// injected into the asking loop's next run by `LooperRunner`.
//
// Effects: `ask`/`feedback.tell` are .create (they push an owner-only notify,
// low-stakes like mail.notify); `ask.answer`/`ask.harvest` are .create (they
// write answer records sourced from the owner); reads are .read.
public enum AskTools {

    public static let all: [Tool] = [ask, answer, answers, harvest, tell, remove]

    public static let ask = Tool(
        id: "ask",
        summary: "Ask the OWNER a question and capture the answer (fire-and-forget). Args: text, [channel=\(AskChannels.ids.joined(separator: "|"))] (default \(AskChannels.defaultId)), [automation=<loop name>] (defaults to the firing loop), [expiresHours=N]. The question is pushed via the chosen channel; the owner's reply is harvested back and injected into this loop's NEXT run - do NOT block waiting. effect=create (owner-only, low-stakes).",
        effect: .create,
        build: { a in _ = try reqLocal(a, "text"); return ("", []) },
        nativeRun: { a in
            try AskService.shared.ask(
                text: reqLocal(a, "text"),
                channel: a["channel"],
                automation: a["automation"],
                expiresHours: a["expiresHours"].flatMap { Int($0) })
        }
    )

    public static let answer = Tool(
        id: "ask.answer",
        summary: "Answer an open question yourself (id, text) - the human channel when you're already in /alfos or the cockpit, instead of replying by mail. Writes the answer so the asking loop sees it next run.",
        effect: .create,
        build: { a in _ = try reqLocal(a, "id"); _ = try reqLocal(a, "text"); return ("", []) },
        nativeRun: { a in
            let id = try reqLocal(a, "id")
            return AskService.shared.answer(id: id, text: try reqLocal(a, "text"))
                ? "✅ answer recorded for #\(id)"
                : "⚠️ #\(id) unknown or already answered"
        }
    )

    public static let answers = Tool(
        id: "ask.answers",
        summary: "Show the operator feedback feed: pending questions, answered questions, and standing directives ([automation=<loop name>] to scope). Read-only inspection - does NOT consume; the loop's prompt is auto-injected with what it needs.",
        effect: .read,
        build: { _ in ("", []) },
        nativeRun: { a in AskService.shared.summary(automation: a["automation"]) }
    )

    public static let harvest = Tool(
        id: "ask.harvest",
        summary: "Poll the async channels (mail) for replies to open questions and record them. Idempotent. Schedule as a `tool` automation (auto.add tool=ask.harvest every=5) so answers are ingested without you in the loop. No args. (iMessage channel temporarily disabled - see AskChannel.swift.)",
        effect: .create,
        build: { _ in ("", []) },
        nativeRun: { _ in
            let n = AskService.shared.harvestAll()
            return n == 0 ? "no new replies" : "✅ \(n) reply(ies) harvested"
        },
        // Runs every few minutes as a scheduled poller: only record an audit row
        // when it actually harvested something (output starts with "✅").
        auditAutoRun: { $0.hasPrefix("✅") }
    )

    public static let tell = Tool(
        id: "feedback.tell",
        summary: "Give your loops a standing DIRECTIVE (human → automations): free-form guidance re-injected every run until it expires. Args: text, [automation=<loop name>] (omit = all loops), [expiresHours=N]. e.g. text=\"stop replying to recruiters\".",
        effect: .create,
        build: { a in _ = try reqLocal(a, "text"); return ("", []) },
        nativeRun: { a in
            AskService.shared.directive(try reqLocal(a, "text"),
                                        automation: a["automation"],
                                        expiresHours: a["expiresHours"].flatMap { Int($0) })
        }
    )

    public static let remove = Tool(
        id: "feedback.rm",
        summary: "Drop a feedback item by id (a stale directive, an obsolete question). Housekeeping; the harvester also auto-prunes expired/old items. Args: id.",
        effect: .create,
        build: { a in _ = try reqLocal(a, "id"); return ("", []) },
        nativeRun: { a in
            let id = try reqLocal(a, "id")
            AskService.shared.remove(id: id)
            return "🗑 feedback #\(id) removed"
        }
    )

    private static func reqLocal(_ a: [String: String], _ k: String) throws -> String {
        guard let v = a[k], !v.isEmpty else { throw ToolError.missingArg(k) }
        return v
    }
}
