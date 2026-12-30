# Alfos

Put Claude Code or Codex to work in your Mail, Calendar and Notes on a schedule. Anything irreversible waits for your tap.

Alfos is an auditable agent harness for macOS: one tool registry, one policy gate, one approval queue and one audit log shared by the CLI, the MCP server and the menu-bar app.

[![CI](https://github.com/alamparelli/alfos/actions/workflows/ci.yml/badge.svg)](https://github.com/alamparelli/alfos/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-lightgrey.svg)](#prerequisites)

<!-- M1: demo video -->
Demo video coming with the first public release.

## Why a harness

Letting an LLM run raw `osascript` against your Mail and Calendar is ungoverned: no record of what it did, no brake, no floor. Alfos replaces that with one surface you can audit:

- **Tool registry.** Named tools (`mail.archive`, `cal.add`, `reminder.add`, `note.update`, `imessage.send`, ...), each with a declared effect: `read`, `create` or `destructive`. Run `alfos tools` for the authoritative list.
- **Policy gate.** An autonomy mode plus allow and deny rules decide, per action, whether it runs now, waits for you, or is refused.
- **Approval queue.** Destructive actions are parked in `~/alfos/pending` until you approve them in the menu-bar app. The agent can queue and reject. It cannot approve.
- **Audit log.** Every decision (run, queued, denied, approved) is appended to a SQLite journal. Each row stores the hash of the previous row, so edits to history are detectable (`alfos audit --verify`). The chain detects modified rows. It does not stop someone with write access from deleting the newest rows, so treat it as tamper-evident, not tamper-proof.

## How it works

```
  Claude Code         Claude Desktop          Codex
      |                     |                   |
      |  alfos CLI          |  MCP over stdio   |  MCP over stdio
      |  (shell)            |                   |
      v                     v                   v
  +-------------+     +--------------------------------+
  |   alfos     |     |           alfos-mcp            |
  |   (CLI)     |     |   (one stdio process per agent)|
  +------+------+     +----------------+---------------+
         |                             |
         +--------------+--------------+
                        v
  +------------------------------------------------------+
  | AlfosCore: the same code path for every surface      |
  |                                                      |
  |   Tools registry --> Policy gate --> Approval queue  |
  |                           |          (~/alfos/pending)
  |                           v                          |
  |                  Audit log (SQLite, hash-chained)    |
  +-----------+------------------------------+-----------+
              |                              ^
              | Apple Events / EventKit      | approve, reject, set autonomy
              v                              |
  Mail, Calendar, Reminders,        Alfos.app (menu-bar)
  Notes, Contacts, Messages,                 ^
  Finder                                     | launchd runs scheduled automations
                                             | through the same gate
```

There is no bridge, no daemon and no socket. `alfos` and `alfos-mcp` are separate processes that each link the same core, read the same config and write to the same queue and audit log on disk. The menu-bar app is the only place where a queued action can be approved. launchd starts automations on their schedule whether or not the app is open.

Because every surface calls the same gate, an external agent cannot exceed the autonomy you set. The guardrails live in the harness, not in the MCP layer.

## Autonomy model

Three modes set the posture. The effect of each tool decides what that means:

|                        | `read` | `create` (draft, reminder, event) | `destructive` (delete, move, send) |
|------------------------|:------:|:---------------------------------:|:----------------------------------:|
| **Panic**              | runs   | asks                              | asks                               |
| **Guarded** (default)  | runs   | runs                              | asks                               |
| **YOLO**               | runs   | runs                              | runs (audit only)                  |

- **Deny rules win in every mode**, YOLO included. They are a floor the agent cannot lower.
- In Guarded, a destructive action runs without asking only if a rule you wrote allows it, and only up to a daily mutation cap.
- **Agents can only lower autonomy.** Raising it (to Guarded or YOLO) is a human action in the app.
- **Integrity check at approval time.** When a destructive action is queued, Alfos stores a SHA-256 digest of its canonical arguments. When you approve, the digest is recomputed. If the queued file no longer matches, the approval is refused and audited as tampered.

## Runs with the app closed (launchd)

Automations are launchd jobs. Once you add one, launchd starts it on schedule: a Claude Code or Codex agent, a harness tool, or a plain script. The job goes through the same gate as everything else, so a destructive step still lands in the queue and waits for you. If the app is closed, the item sits in `~/alfos/pending` until you open it. Nothing resident needs to be running in between.

## Install

- **DMG.** Download the latest build from [GitHub Releases](https://github.com/alamparelli/alfos/releases/latest), drag Alfos to `/Applications`, and launch it.
- **Homebrew.** `brew install --cask alamparelli/tap/alfos`.
- **From source.** See [Build & run](#build--run).

## Prerequisites

- **macOS 14 or later** (Apple Silicon or Intel).
- **Xcode 16 or later** to build from source (the app target uses synchronized folder groups). CI builds with the Xcode that ships on the GitHub `macos-latest` runner, see `.github/workflows/ci.yml`.
- **An agent** to drive it: [Claude Code](https://claude.com/claude-code), Claude Desktop or Codex.
- **tmux** (optional). Headless automations run directly without it. With tmux installed, each run is hosted in a tmux session you can attach to for a live view.
- **Gmail archive** (optional). Mail.app's AppleScript layer cannot archive Gmail, so Alfos archives Gmail accounts over IMAP. That needs a Gmail app password, stored in the Keychain.

## Build & run

```bash
# Core library, CLI and MCP server
swift build                       # .build/debug/alfos and alfos-mcp
scripts/test.sh                   # the test suite, always through this script

# The menu-bar app (signing, entitlements and Info.plist live in the Xcode project)
xcodebuild -scheme Alfos -configuration Debug build
```

Use `scripts/test.sh` and not bare `swift test`: on current toolchains `swift test` fails to link Swift Testing ("library 'Testing' not found"), and the script adds the missing framework search path.

On first launch macOS asks for permission once per binary that touches your apps. Alfos runs as three separate identities (the app, the `alfos` CLI and the `alfos-mcp` server), so expect Automation prompts for each of them. This is normal. If prompts repeat or an app is refused, see [docs/troubleshooting.md](docs/troubleshooting.md).

## Connect an agent

Agents reach Alfos through `alfos-mcp`, the MCP server bundled in the app at `Alfos.app/Contents/Helpers/alfos-mcp`. It speaks MCP over stdio, so the agent starts it as a local process.

**One click.** Open Settings > Connect and press the button next to your client. Alfos writes its server entry into that client's own config and keeps a `.alfos-backup` copy first. Quit and reopen desktop apps. CLIs pick it up on their next run.

**Manually.** Point the client at the binary.

Claude Code:

```bash
claude mcp add -s user alfos /Applications/Alfos.app/Contents/Helpers/alfos-mcp
```

Claude Desktop (`claude_desktop_config.json`, in the Claude folder under `~/Library`):

```json
{
  "mcpServers": {
    "alfos": { "command": "/Applications/Alfos.app/Contents/Helpers/alfos-mcp" }
  }
}
```

Codex (`~/.codex/config.toml`):

```toml
[mcp_servers.alfos]
command = "/Applications/Alfos.app/Contents/Helpers/alfos-mcp"
```

Grok Build:

```bash
grok mcp add -s user alfos /Applications/Alfos.app/Contents/Helpers/alfos-mcp
```

Agents with a shell can also call the CLI directly:

```bash
alfos tools                                   # every tool and its effect
alfos run mail.headers account=all count=10   # a read, runs now
alfos run mail.delete olderThan=90d           # destructive, queued for approval
alfos approvals                               # what is waiting
alfos reject <id> --reason "not that one"     # an agent can reject...
alfos audit --limit 20                        # the journal
# ...but approving is human-only: do it in the menu-bar app.
```

### Compatibility

Tested means the three checks pass on the latest release: tools visible, a read and a create, a destructive action queued.

| Tested | Untested |
|--------|----------|
| Claude Code | OpenCode ([#35](https://github.com/alamparelli/alfos/issues/35)) |
| Claude Desktop (Apple Silicon) | Cursor ([#34](https://github.com/alamparelli/alfos/issues/34)) |
| Codex | Windsurf ([#36](https://github.com/alamparelli/alfos/issues/36)) |
| Grok Build | Cline ([#33](https://github.com/alamparelli/alfos/issues/33)) |
| pi (through the `alfos` CLI) | Zed ([#37](https://github.com/alamparelli/alfos/issues/37)) |
| omp (through the `alfos` CLI) | Claude Desktop on Intel ([#32](https://github.com/alamparelli/alfos/issues/32)) |

Any client that can run a local stdio MCP server should work, but until the three checks are reported for it, it is listed as untested. Agents without MCP support can call the `alfos` CLI from their shell instead, as pi and omp do. Reports are welcome.

## Compared to

- **Claude scheduled tasks.** They need the app open, and an unattended run either stalls on a permission prompt or is set to always allow. Alfos runs from launchd with the app closed, and anything irreversible waits in a queue instead of stalling or auto-running.
- **OpenClaw.** An agent with a shell and no per-action gate. Alfos gives the agent named tools with declared effects, and the gate sits between every call and your apps.
- **Apple MCP servers.** They expose tools to an agent but have no approval queue, no audit log and no scheduler. Alfos adds all three around the same kind of tools.
- **apple-mcp.** Archived upstream.

## Tools

Alfos exposes 66 tools. Every tool has a declared effect: `read` runs now, `create` runs now in Guarded and YOLO, `destructive` waits in the approval queue (and runs in YOLO). List them with their effects and arguments at any time:

```bash
alfos tools
```

That output is the authoritative list. The tables below group it by domain.

### Mail

| Tool | Effect | What it does |
|------|--------|--------------|
| `mail.accounts` | read | List every Mail.app account and its mailboxes. Call this first to learn the exact names. |
| `mail.headers` | read | List date, sender and subject of a mailbox. |
| `mail.audit` | read | Per-message size and sender of a mailbox, for space audits and delete dry-runs. |
| `mail.search` | read | Search across accounts and mailboxes by sender, date, size, subject, status or attachment. |
| `mail.body` | read | Read the cleaned body text of one message. |
| `mail.open` | read | Open a message in Mail.app and bring it to the front. |
| `mail.messageId` | read | Print the RFC Message-ID of matching messages. |
| `mail.thread` | read | Read a whole conversation thread in one call. |
| `mail.draft` | create | Create a draft. |
| `mail.notify` | create | Send an email to the owner address configured in Settings. Cannot reach anyone else. |
| `mail.send` | destructive | Send an email. |
| `mail.reply` | destructive | Reply to a message, threaded and quoted. |
| `mail.replyAll` | destructive | Reply to all on the newest matching message. |
| `mail.forward` | destructive | Forward a message to a new recipient. |
| `mail.delete` | destructive | Move matching messages to Trash. |
| `mail.move` | destructive | Move matching messages to another folder. |
| `mail.archive` | destructive | Archive matching messages out of a mailbox (IMAP for Gmail, "Archive" folder otherwise). |
| `mail.flag` | destructive | Flag or unflag matching messages. |
| `mail.junk` | destructive | Mark or unmark matching messages as junk. |

### Calendar

| Tool | Effect | What it does |
|------|--------|--------------|
| `cal.find` | read | List events across all calendars including iCloud (EventKit). |
| `cal.add` | create | Create an event. |
| `cal.update` | create | Update the single event matching a filter. Refuses on zero or several matches. |
| `cal.delete` | destructive | Delete the single event matching a filter. Refuses on zero or several matches. |

### Reminders

| Tool | Effect | What it does |
|------|--------|--------------|
| `reminder.lists` | read | List every Reminders list, grouped lists included, with counts. |
| `reminder.find` | read | List reminders, optionally for one list. |
| `reminder.add` | create | Create a reminder, with an optional due date and time. |
| `reminder.addList` | create | Create a Reminders list. No-op if it exists. |
| `reminder.renameList` | create | Rename a Reminders list. |
| `reminder.update` | create | Set a new due date on the single matching reminder. |
| `reminder.complete` | create | Mark matching reminders complete, or reopen them. |
| `reminder.delete` | destructive | Delete matching reminders. |
| `reminder.deleteList` | destructive | Delete a list and every reminder in it. |
| `reminder.clearCompleted` | destructive | Delete completed reminders only. |

### Notes

| Tool | Effect | What it does |
|------|--------|--------------|
| `note.list` | read | List Notes folders with their note count. |
| `note.find` | read | List notes, optionally filtered by name or body text. |
| `note.read` | read | Read the plain-text body of the single matching note. |
| `note.open` | read | Open Notes.app on the first matching note. |
| `note.add` | create | Create a note (the body is HTML). |
| `note.update` | create | Append to or replace the body of the single matching note. |
| `note.delete` | destructive | Delete matching notes (they land in Recently Deleted). |

### Contacts, Messages, Finder, Apps

| Tool | Effect | What it does |
|------|--------|--------------|
| `contact.find` | read | Find people by name or email. |
| `contact.add` | create | Create a contact. |
| `imessage.read` | read | Read recent inbound iMessages from the Messages database (needs Full Disk Access). |
| `imessage.notify` | create | Send an iMessage to the owner handle configured in Settings. Cannot reach anyone else. |
| `imessage.send` | destructive | Send an iMessage to a recipient. |
| `finder.reveal` | read | Reveal a file or folder in Finder. |
| `photo.list` | read | List photos with their UUID and date taken. |
| `photo.export` | create | Copy chosen photos, or those of given days, to a folder as downsized JPEGs, without changing the library. |
| `photo.albumAdd` | create | Add photos to a Photos album, creating it if missing. |
| `photo.albumRename` | create | Rename a Photos album. |
| `app.quit` | create | Gracefully quit Mail, Contacts, Calendar, Notes, Messages or Reminders. |

### Automations

| Tool | Effect | What it does |
|------|--------|--------------|
| `auto.list` | read | List automations: kind, schedule, enabled, last run and exit. |
| `auto.log` | read | Tail an automation's log. |
| `auto.add` | destructive | Create an automation (agent, script or tool) with a schedule. Queues for approval in Guarded. |
| `auto.edit` | destructive | Edit an automation. Queues for approval in Guarded. |
| `auto.enable` | create | Enable an automation. |
| `auto.disable` | create | Disable an automation without deleting it. |
| `auto.run` | create | Trigger an automation now, detached. |
| `auto.rm` | destructive | Delete an automation and its launchd agent. |

### Questions and directives

| Tool | Effect | What it does |
|------|--------|--------------|
| `ask` | create | Ask the owner a question by mail or cockpit. The answer is injected into the automation's next run. |
| `ask.answer` | create | Answer an open question yourself. |
| `ask.answers` | read | Show pending and answered questions and standing directives. |
| `ask.harvest` | create | Poll the mail channel for replies to open questions. Meant to run as a scheduled tool automation. |
| `feedback.tell` | create | Give your automations a standing directive, re-injected on every run until it expires. |
| `feedback.rm` | create | Drop a feedback item by id. |

### Operating manual

| Tool | Effect | What it does |
|------|--------|--------------|
| `how_it_works` | read | Return the Alfos operating manual: policy model, effect classes, approval queue, tool catalog and the automation completion contract. |

## Automations

Automations are recurring local jobs run by launchd, with the app closed. Each one is a folder under `~/alfos/automations` and is one of three kinds:

- **agent**: a Claude Code, Codex, `agy`, Grok or Mistral Vibe agent fed a prompt.
- **script**: a shell command.
- **tool**: a harness tool with fixed arguments, for example `ask.harvest` every five minutes.

Schedules are `every=MINUTES`, `at=HH:MM` (daily), `hours=8,12,16` or `weekday=mon at=HH:MM`.

```bash
alfos run auto.add name=morning-triage at=08:00 prompt="Summarize unread mail and queue anything that needs a reply"
alfos run auto.list
alfos run auto.run name=morning-triage      # trigger now, detached
alfos run auto.log name=morning-triage      # follow what happened
```

Every `auto.*` call goes through the same gate and is audited. Creating or editing an automation is a `destructive` effect, so in Guarded it waits in the approval queue and the approval card shows the full command or prompt and the bypass flag. A `tool` automation goes through the gate again each time it fires, and an `agent` automation does so for the Alfos tools it calls. A `script` automation is raw shell run by launchd, outside the gate.

- **tmux is optional.** With tmux installed, a headless agent run is hosted in a detached tmux session you can attach to for a live view (the log prints the attach command, and the app has an "Open live run" action). Without tmux, the run falls back to a plain headless process with its output in the log.
- **Unattended permissions.** Nobody is there to answer a permission prompt. By default an unattended Claude Code run uses its auto permission mode and denies every remaining prompt, so it routes around the obstacle instead of hanging.
- **Unattended bypass** is a per-automation toggle (`bypass=true`) and is off by default. When on, the client runs with its permission prompts and sandbox disabled (`--dangerously-skip-permissions` for Claude Code and `agy`, `--dangerously-bypass-approvals-and-sandbox` for Codex, `--always-approve` for Grok, `--approval-policy auto-approve` for Vibe). The only control left is Alfos, and only for actions that go through Alfos tools. Turn it on only for automations you trust end to end.
- **Completion.** An agent signals that it is done by running `alfos auto-done` (or `alfos auto-done 1` on partial failure). The supervisor then closes the session from outside, so the agent never has to kill itself.

In YOLO, `auto.add` and `auto.edit` run without a queue entry. If agents must not schedule work at all, use Panic or a deny rule on the `auto.*` tools. `auto.enable`, `auto.disable` and `auto.run` act on an automation you already approved and run immediately.

## Safety model

The full analysis is in [docs/threat-model.md](docs/threat-model.md). To report a vulnerability, see [SECURITY.md](SECURITY.md). The short version:

**Trust boundary.** Alfos gates everything that goes through Alfos tools, and nothing else. A call from the `alfos` CLI, the `alfos-mcp` server or the app is evaluated by one policy function inside one runner, so no surface has a back door. An agent that also has a shell or a file editor has other ways to reach your apps and your files (raw `osascript`, editing `~/alfos`). Alfos neither sees nor blocks those, so it is only as strong as the rest of the agent's permissions. It does not sandbox the agent, filter what it reads or inspect what it sends to its model provider.

**Three macOS identities.** Privacy permissions (Automation, Contacts, Full Disk Access) are granted per binary. Alfos has three: the app, the `alfos` CLI and the `alfos-mcp` server. Each needs its own grant, so review them in System Settings and revoke what you no longer use.

**Data directory.** `~/alfos` holds the config, the approval queue, the audit database and the automations. It is created with owner-only permissions (`0700`), which keeps other users out.

**Residual risk: same-user processes.** Permissions do nothing against code running as you. A process with your user id can edit `config.json` (including the autonomy mode), the pending entries, the rules, the audit rows and the automations. A "human only" action is enforced by the code paths, not by file permissions.

**Approval integrity.** The app records a SHA-256 digest of a queued action's arguments the first time it reads the entry, and recomputes it at approval. If the entry changed in between, the approval is refused and audited as `tampered`. This narrows the window but does not remove the same-user risk: an entry edited before the app first read it is not detected.

**Audit log.** Every call and decision is a row in a SQLite journal, and each row stores the hash of the previous one, so a modified row breaks the chain (`alfos audit --verify`). It is tamper-evident, not tamper-proof: someone with write access can still delete the newest rows, and writing the log is best effort. Treat it as a reliable record of what honest components did, not as forensic proof against a hostile local process.

**Close the gap on the agent side.** Alfos gates everything that goes through Alfos tools; pair it with these deny rules so your agent has no other route. For Claude Code, add this to `.claude/settings.json`:

```json
{
  "permissions": {
    "deny": [
      "Bash(osascript:*)",
      "Bash(osascript *)",
      "Bash(launchctl:*)",
      "Bash(launchctl *)",
      "Bash(open -a Mail*)",
      "Bash(sqlite3 *Mail*)",
      "Bash(sqlite3 *Messages*)",
      "Bash(defaults write com.apple.mail*)",
      "Read(~/Library/Mail/**)",
      "Read(~/Library/Messages/**)",
      "Read(~/Library/Calendars/**)",
      "Read(~/Library/Group Containers/group.com.apple.notes/**)",
      "Read(~/Library/Reminders/**)",
      "Edit(~/alfos/**)",
      "Write(~/alfos/**)"
    ]
  }
}
```

The list is a starting point: without these rules in place, a direct AppleScript or shell call can still reach Mail, Calendar, Notes, Reminders, Messages and launchd without going through Alfos. The last two rules protect the Alfos data directory. Deny rules are enforced before any allow rule, so they hold even if you allow broad shell access elsewhere. They protect against the agent, not against other processes. The full model is in [docs/threat-model.md](docs/threat-model.md).

## Repo layout

```
Sources/                                      Swift sources, one folder per target
Sources/AlfosCore                             harness library: tool registry, policy, approval queue, audit, services
Sources/AlfosCore/Automations                 launchd automations engine (store, plist, runner, agent clients)
Sources/AlfosCore/Feedback                    owner questions and standing directives for automations
Sources/AlfosCore/Resources                   bundled operating manual and localized strings
Sources/AlfosCLI                              the alfos command line
Sources/AlfosMCP                              alfos-mcp, the MCP server over stdio
Sources/AlfosApp                              the menu-bar app (approvals, settings, automations)
Sources/AlfosApp/Assets.xcassets/AppIcon.appiconset   app icon (trademarked, see below)
Sources/AlfosApp/Resources                    app localized strings
Tests/AlfosCoreTests                          unit tests for the core library
scripts/                                      build, test, release and repo-hygiene scripts
scripts/fixtures                              fixtures for the personal-data check
docs/                                         threat model, policy, architecture, troubleshooting
skills/                                       Claude Code skills (alfos, alfos-add-tool)
.github/                                      CI workflow, issue and PR templates
```

## Claude Code skill

The repo ships two Claude Code skills, `skills/alfos` and `skills/alfos-add-tool`. Install them with:

```bash
scripts/install-skills.sh               # symlink both into ~/.claude/skills
scripts/install-skills.sh --uninstall   # remove the symlinks
```

The script symlinks, so Claude Code always reads the copy in your checkout. Set `CLAUDE_SKILLS_DIR` to use another skills directory. Skills load at session start, so open a new session afterwards.

The `alfos` skill makes natural-language requests go through Alfos instead of raw `osascript`: "triage my inbox", "reply to this mail", "remind me tomorrow at 9", "add a calendar event", "create a note", "find this contact", or "run this prompt every morning at 8". It covers Mail, Calendar, Reminders, Notes, Contacts, Messages, Finder and automations. The `alfos-add-tool` skill is the sanctioned path when a capability is missing: add a tool to the registry, classify its effect, rebuild and verify, rather than working around the harness.

## Coming from apple-mcp?

apple-mcp is archived upstream. Alfos covers the same apps (Mail, Calendar, Reminders, Notes, Contacts, Messages) and adds an approval queue, an audit log and a scheduler around them. To switch, install Alfos (see [Install](#install)), connect your agent from Settings > Connect or with the `claude mcp add` command in [Connect an agent](#connect-an-agent), then remove the apple-mcp entry from your client config. Tool names are different, so run `alfos tools` to see the equivalents. Reads work as before, and destructive actions now wait for your tap in the menu-bar app.

## Trademark

The name "Alfos" and the app icon are reserved and are not covered by the MIT License. Forks that redistribute the app must rename it and change the icon, see [TRADEMARKS.md](TRADEMARKS.md).

## Support

- Issues: [alfos.ai/issues](https://alfos.ai/issues)
- Docs: [alfos.ai/docs](https://alfos.ai/docs)

## History

Alfos was developed privately since 2026 as an internal harness for the author's own Mac. It was open-sourced at 0.4.0. Earlier versions were private.
