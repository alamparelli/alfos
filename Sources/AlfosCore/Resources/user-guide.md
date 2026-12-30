# How Alfos works

Alfos is an **auditable agent** for your Mac. An AI assistant (Claude, Codex or
Grok) can read and act on your mail, calendar, reminders, notes, contacts and
messages - but only through Alfos, where every action is logged and the risky
ones wait for your approval.

## You're always in control

Alfos has three autonomy levels - set them on the **Policy** tab:

- **Panic** - nothing changes without you. Only reads run; every create and every
  destructive action waits for your approval.
- **Guarded** (default) - low-stakes creations (a draft, a reminder, an event, a
  note) just happen; anything destructive (send, delete, move, archive) waits.
- **YOLO** - everything runs immediately. Still fully audited, and any **deny**
  rule you set still blocks - even here.

The assistant can lower the level for a task but can **never raise it**. Only you
do that.

## The approval queue

When the assistant tries something risky, it doesn't happen - it lands in the
**approval queue** in the menu-bar cockpit. You approve or reject it there.
**The assistant can never approve its own actions**, and it can't touch the
queue. That's the core guarantee.

## Rules (Policy tab)

Layer exceptions on top of the slider: *allow* a specific safe action to run
without asking, or *deny* something so it's blocked at every level. The assistant
can *propose* rules, but only you accept them.

## Automations

An **automation** is a recurring job Alfos runs for you on a schedule, locally (it
uses macOS launchd) even when the cockpit is closed. You set them up on the
**Automations** tab. There are three kinds:

- **AI agent** - a prompt your assistant (Claude, Codex, Antigravity, Grok or Mistral Vibe) runs on a
  cadence. For example: *"every morning at 8, summarize my unread mail and send me
  a digest"*, or *"every hour, sort new mail into the right folders."*
- **Script** - a plain shell command on a schedule, no AI involved (a backup, a
  sync, a deploy).
- **Tool** - a single Alfos action on a cadence (for instance an email reminder to
  yourself every morning).

You pick when each one runs: every few minutes, daily at a set time, or at chosen
hours of the day.

Automations stay safe: **every run goes through the same approval queue and the
same autonomy level** as everything else. A scheduled agent that tries to send or
delete still waits for you, unless a rule or YOLO lets it through. Nothing risky
happens behind your back.

Each automation is simply a folder under `~/alfos/automations/<name>` with its
instructions, its schedule and a running journal. From the Automations tab you can
enable, disable, run-now, edit, read the log, or open the folder.

## Connecting your AI assistant

On the **Connect** tab, wire Alfos into your MCP client (Claude Desktop, Codex,
Cursor…). Every client routes through the same approval queue and audit trail.
The assistant can call `how_it_works` to read its own operating manual.

## Your data

Everything stays on your Mac. Mail moves over IMAP with an app-specific password
stored in your Keychain. The audit log, rules, queue and your automations all live
under `~/alfos`. Nothing is sent to Alfos servers - there are none.
