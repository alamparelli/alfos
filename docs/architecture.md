# Alfos - durable architecture

> The cross-cycle, durable view. This file holds the invariants that every
> cycle must honor.

## One-liner

Alfos is the **auditable undo-net** between a terminal agent (Claude Code, Codex)
and your machine. The agent acts through a single CLI; every action passes one
gate that decides **auto / ask / deny** from *reversibility × per-family autonomy
× rules*, captures an **inverse** for everything reversible, and writes an
**append-only journal** that doubles as the undo-log.

## The five invariants (never violate)

1. **One gate.** Every action - `run`, `exec`, `undo`, from CLI / MCP / cockpit /
   scheduler - passes through `HarnessRunner → ActionPolicy.evaluate`. No side door.
2. **deny-floor is absolute.** A matching `deny` rule blocks at *every* autonomy
   level, including `yolo`. This is what makes high autonomy acceptable.
3. **Human-only escalation.** Only the human cockpit may *raise* autonomy or *apply*
   an allow-rule. Agents may only *lower* autonomy, *add* deny-rules, *propose*,
   and *undo*. An agent never approves its own queued action.
4. **Audit is append-only and is the undo spine.** Never update/delete. Every
   action + decision is logged with actor + reason; reversible actions link an
   `UndoRecord`.
5. **Learning is mechanical.** Counts only (`COUNT`/`GROUP BY`), no message content,
   no summarization. Alfos counts; the LLM judges.

## Governance model - cooperative

Alfos governs **what is routed through it**. It is not (yet) in the data path, so
it cannot stop an agent that has raw capabilities from acting beside it. The
honor-system is made real by two things: the **agent skill** (instructs the agent
to route every sensitive op through `alfos`) and **capability-granting** (the
human gives the agent only the gated path, not the raw one). Enforcing governance
(Alfos as the only door) is a deferred concern for the untrusted-agent segment.

## Surfaces

- **CLI (primary).** `alfos run <tool>` (native curated catalog) + `alfos exec --
  <cmd>` (universal gated escape hatch). Pay-per-call: no persistent tool-schema
  tax in the agent's context.
- **MCP shim (secondary adapter).** `alfos-mcp` exposes the *same* tools over
  JSON-RPC stdio for GUI agents that cannot shell out. Adds zero capability.
- **UDS bridge.** `AlfosMCPBridge` pumps stdio↔Unix-socket with peer-auth (UID +
  Team ID) so it works under the Claude Desktop sandbox.
- **Cockpit (human).** Menu-bar app: approve/reject the irreversible asks, **undo**
  recent reversible actions, set per-family autonomy, review the journal.

## Decision function

```
decide(action) =
  deny-floor      → any matching deny rule wins, at every level   (DENY)
  else allow      → most-specific allow rule (Guarded only)       (AUTO)
  else autonomy(family) applied to reversibility:
        read         → AUTO (unless an explicit deny)
        reversible   → AUTO in Guarded/yolo (+capture undo); ASK in panic
        irreversible → ASK, unless yolo
```

## Conventions

- One decision gate: `HarnessRunner` run/exec/undo all go through `ActionPolicy.evaluate`.
- CLI-first (`alfos run`, `alfos exec`); MCP is a thin secondary adapter.
- Reversibility-first (read, reversible, irreversible): reversible actions auto-run
  and capture an undo inverse; friction only applies to the irreversible.
- Autonomy is set per family. Raising autonomy and applying allow-rules are human-only.
- Tool ids are dot-namespaced (`mail.archive`); on the MCP wire the dot becomes an underscore.
- Non-sandboxed Developer ID app, state in `~/alfos`.

## Persistence

One `alfos.sqlite` (GRDB): `audit`, `policy_rules`, `undo_log`, `learning_corpus`,
`rule_proposals`, `scheduled_jobs`, `app_state`. Non-secret config in
`config.json`; IMAP app-passwords in the Keychain. All under
`~/alfos` (non-sandboxed Developer ID).

## Stack

Swift 5.9+ · GRDB 6.29 · SwiftUI (cockpit) · osascript + EventKit/Contacts (native
providers) · macOS 14+. Bundle `be.obsidian-it.alf`, app group
`group.be.obsidian-it.alf`.
