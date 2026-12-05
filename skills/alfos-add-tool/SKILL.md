---
name: alfos-add-tool
description: >-
  Extend the Alfos harness with a NEW capability when an existing tool can't do what's needed, instead of routing around the harness with raw osascript. Codifies the "the harness can't do X → add a Tool to HarnessTools.swift, classify its Effect, rebuild, verify" loop. Use when an `alfos run …` need has no matching tool, when an existing tool is too restrictive (e.g. `reminder.add` is date-only and you need a timed reminder, `imessage.send` is [approval] and you need an unsupervised path), or when the user says "ajoute un tool au harness", "étends Alfos", "add an alfos tool", "le harness ne sait pas faire X". This is the sanctioned response to a harness gap. See rule 2 of the `alfos` skill. NOT for using existing tools (use `/alfos`).
---

# alfos-add-tool

The Alfos harness (`alfos` CLI, repo checkout) is the auditable, journaled gateway to local Mac actions. Its second hard rule: **if the harness can't do what's needed, extend the harness; don't route around it with raw osascript.** This skill is that procedure, made repeatable. The pattern (`mail.messageId`, `mail.notify` were both added this way in a single day) recurs identically; this encapsulates it.

## When to invoke

- An `alfos run …` need has **no matching tool** (`alfos tools` confirms the gap).
- An existing tool is **too restrictive** for the use case:
  - `reminder.add` is **date-only**. A timed reminder (09:57 / 12:32) needs a new or extended tool.
  - `imessage.send` is **[approval]**. An unsupervised loop needs a tool whose effect allows it (carefully).
- The user asks to "ajoute un tool", "étends le harness", "add an alfos tool".

Do **not** reach for raw `osascript` to fill the gap. That bypasses the journal, the approval queue and the policy slider, which is the whole point of Alfos.

## Pre-flight

1. Run `alfos tools` to confirm the capability is genuinely missing (the doc lags the binary; the live list is truth).
2. Binary: the installed `/Applications/Alfos.app/Contents/Helpers/alfos`, else a local build at `.build/debug/alfos`.
3. Decide the **execution kind**:
   - **OSAScript tool**: drives a scriptable app (Mail, Notes, Messages, Finder). `build` returns an AppleScript source + positional argv.
   - **Native tool**: needs an API AppleScript can't reach reliably (EventKit for iCloud Calendar/Reminders, Contacts framework, filesystem). Set `nativeRun:` and have `build` return `("", [])`. May require a new service file (e.g. `CalendarService.swift`, `RemindersService.swift`).

## Anatomy of a Tool

All tools live in `Sources/AlfosCore/HarnessTools.swift` (a `Tool` struct, defined at the top of that file). Key fields:

- `id`: the dotted name (`"reminder.addTimed"`).
- `summary`: shown by `alfos tools`; document args + effect inline. Be precise about effect routing.
- `effect: Effect`: **the policy tag**, three cases:
  - `.read`: changes nothing, always runs immediately.
  - `.create`: reversible / low-stakes write (draft, reminder, event). Runs now in Guarded/YOLO, **no approval**.
  - `.destructive`: irreversible / high-stakes (send, delete, move, archive). **Always queues for approval** below YOLO.
  - ⚠️ Classify honestly. `.create` skips the approval queue, so only use it when the action truly is low-stakes and reversible (cf. `mail.notify`, which is `.create` *only because* it can reach a single hardcoded owner address).
- `build:` takes `([String:String]) throws -> (script, argv)`. Validate args with `req`/`opt`; return the AppleScript + ordered argv.
- `nativeRun:` (optional): native execution; the runner checks this **before** osascript.
- `preview:` (optional): read-only impact string shown on the approval card (e.g. "594 message(s), 96.7 MB").
- `transform:` (optional): clean stdout before display.

### OSAScript tool skeleton

```swift
public static let reminderAddTimed = Tool(
    id: "reminder.addTimed",
    summary: "Add a reminder with a time-of-day (name, [list], due=YYYY-MM-DD, time=HH:MM). effect=create.",
    effect: .create,
    build: { a in
        (addTimedScript, [try req(a, "name"), opt(a, "list", ""),
                          try req(a, "due"), try req(a, "time")])
    }
)
```

### Native (EventKit etc.) tool skeleton

```swift
public static let calFind = Tool(
    id: "cal.find",
    summary: "List events across ALL calendars incl. iCloud. Read-only, native EventKit.",
    effect: .read,
    build: { _ in ("", []) },          // native, see nativeRun
    nativeRun: { a in
        let days = Int(opt(a, "days", "7")) ?? 7
        return try CalendarService.find(days: days, contains: opt(a, "contains", "").nilIfEmpty)
    }
)
```

## Procedure

1. **Define the tool** in `Sources/AlfosCore/HarnessTools.swift`. Reuse the arg helpers (`req`, `opt`, `hasAnyCriterion`) and existing scripts/services. Pick the `Effect` deliberately.
   - If it's an osascript tool, add the AppleScript source string near the other script constants in the same file.
   - If it's native, add (or extend) the service file under `Sources/AlfosCore/` and call it from `nativeRun`.
2. **Register it** in the `Tools.all` array (~line 146 of HarnessTools.swift). A tool not in `all` is invisible to the CLI, MCP and cockpit.
3. **Respect the architecture rule**: no GOD files. HarnessTools.swift is already ~1800 lines; keep new *logic* in a service, leave only the `Tool` declaration + script string here. Don't inline a 200-line implementation.
4. **Build**: from the repo root, run `swift build` (output at `.build/debug/alfos`).
5. **Verify**:
   - `alfos tools | grep <id>`: the tool should appear.
   - Run it for real: `alfos run <id> key=value …`. A `.read`/`.create` runs now; a `.destructive` returns a `pending` line with `id=…` and waits in the cockpit (expected).
6. **If it needs a new dependency or surfaces in the MCP bridge**, check `Sources/AlfosMCP*` pick it up automatically (they enumerate `Tools.all`). Usually no extra wiring is needed.

## Done criteria

- `alfos tools` lists the new id with an accurate summary.
- A real `alfos run` exercises it end-to-end (or queues correctly if destructive).
- Effect is classified so the autonomy slider treats it correctly (no destructive action sneaking through as `.create`).
- Logic lives in a service, not piled into HarnessTools.swift.

## Reference

- `Sources/AlfosCore/HarnessTools.swift`: `Effect` enum, `Tool` struct, `Tools.all` registry.
- `Sources/AlfosCore/HarnessRunner.swift`: dispatch (nativeRun vs osascript, effect → pending queue).
- `Sources/AlfosCore/CalendarService.swift`, `RemindersService.swift`: native service examples. (The contact tools are AppleScript-backed entries in `HarnessTools.swift`.)
- Prior additions to model on: `mail.messageId` (read), `mail.notify` (create, owner-locked), `cal.add` (create), the EventKit reminder tools.
- The `/alfos` skill is the consumer side; its rule 2 is what this skill operationalizes.
