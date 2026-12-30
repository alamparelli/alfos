---
name: alfos
description: >-
  Do ANYTHING on this Mac's local apps through the auditable Alfos OSAScript harness (the `alfos` CLI) instead of raw osascript/AppleScript. Single entry point for Mail, Calendar (iCloud, EventKit), Reminders / to-dos, Notes, Contacts, Messages (iMessage/SMS), Finder, AND local scheduled AUTOMATIONS (the looper engine, `auto.*` tools): recurring Claude Code agents, scripts and harness tools that run via launchd. Use whenever the user wants to: read / triage / clean / reply / draft / archive email; add / find / update / delete a calendar event; add / find / complete a reminder or to-do; create / find / update / delete a note; find / add a contact; send an iMessage or SMS; reveal a file in Finder; OR schedule a recurring local agent/script, "crée un loop / une automation", "un agent qui tourne toutes les X / tous les jours à H", "une veille", "un agent autonome qui gère/vérifie/surveille …", "schedule a local agent", "run this prompt every …", "un script qui tourne tous les jours", "planifie cette commande (sans LLM)". Other trigger phrases (FR+EN, non-exhaustive): "process emails", "triage inbox", "clean my mailbox", "traiter les emails", "faire du cleanup", "réponds à ce mail", "ajoute un rappel", "mets un rappel", "rappelle-moi", "ajoute une tâche", "add a reminder", "remind me", "ajoute un événement", "mets ça dans mon agenda/calendrier", "add a calendar event", "crée une note", "prends note", "create a note", "ajoute un contact", "envoie un iMessage / SMS", "montre-moi ce fichier dans le Finder". NOT for cloud/harness crons (CronCreate, /schedule) or one-shots. If the user wants a local-app action that the harness can't yet do, ADD it to the harness code (Sources/AlfosCore/HarnessTools.swift), never work around the harness with raw osascript. Every destructive action queues for human approval in the Alfos cockpit (menu bar).
---

# Alfos: auditable harness for local Mac actions

> **FIRST STEP, EVERY SESSION: run `alfos tools`.**
> Tools are added to the harness **continually**, so the lists in this doc are a point-in-time **snapshot that WILL lag the binary**. The live `alfos tools` output is the single source of truth: never conclude a capability is missing (or assume one exists) from this doc alone.
>
> Binary: use `/Applications/Alfos.app/Contents/Helpers/alfos` (the app's bundled CLI, the reliable path). Do not rely on `alfos` being on PATH. Quick setup each session: `ALFOS=/Applications/Alfos.app/Contents/Helpers/alfos` then `"$ALFOS" tools` / `"$ALFOS" run <id> …`.

## The rule

Alfos is an **auditable OSAScript harness** that drives the Mac's local apps via the `alfos` CLI and **journals every call**. Read-only tools run immediately; destructive ones queue to the **Alfos cockpit** (menu-bar app) and execute only on human approval.

Two hard rules, in order:

1. **Never shell raw `osascript` / AppleScript for Mail, Calendar, Reminders, Notes, Contacts, Messages or Finder.** Go through `alfos run …`. Raw osascript bypasses the journal, the approval queue and the policy slider, which is the whole point of Alfos. (The one sanctioned raw-osascript exception is the bulk-sender aggregation in the mail-cleanup path, §Mail, where it's a read-only count.)
2. **If the harness can't do what's needed, extend the harness; don't route around it.** Add a `Tool` in `Sources/AlfosCore/HarnessTools.swift` (and a native service if it needs EventKit/etc., like `CalendarService`), rebuild (`swift build`), then use it. A missing capability is a harness gap to close, not an osascript excuse.

## Tool inventory (snapshot, confirm with `alfos tools`)

Run a tool: `alfos run <id> key=value …`. Args in `[brackets]` are optional. `[approval]` = queues to cockpit; `[create]` = runs now in Guarded/YOLO (low-stakes); read-only tools always run now.

### Discovery: CALL THE RELEVANT ONE FIRST (never guess names)
- `mail.accounts`, every Mail account + its mailboxes (exact `account=` / `mailbox=` names).
- `reminder.lists`, every Reminders list (FLAT, incl. lists nested in groups/folders, native EventKit; AppleScript hides grouped lists) with active + completed counts.
- `note.list`, Notes folders + note counts.
- `cal.find [days=7] [contains=]`, events across ALL calendars **incl. iCloud** (EventKit). Also the read for "what's on my calendar".

### Mail (read)
- `mail.headers account=A mailbox=M [limit=N]`, `date || from || subject`.
- `mail.search [account=all|A] [mailbox=all|M] <≥1 criterion> [limit=50]`, search WITHOUT naming each box; `account/mailbox || date || size || from || subject`.
- `mail.audit account=A mailbox=M [criteria…] [limit=N]`, per-message `date || size || from || subject`; the delete/move **dry-run**.
- `mail.body account=A mailbox=M (subject= OR subjectContains=) [from=]`, cleaned body of the first match (for drafting/reading).

### Mail (mutating)
- `mail.draft to= subject= body=`, **[create]** Mail.app draft (non-destructive, runs now).
- `mail.send to= subject= body=`, **[approval]** new message (no thread).
- `mail.reply account=A mailbox=M (subject= OR subjectContains=) [from=] body=`, **[approval]** threaded + quoted reply. Use this for replies, not mail.send.
- `mail.replyAll …`, **[approval]** reply-to-all (same args).
- `mail.forward account=A mailbox=M (subject= OR subjectContains=) [from=] to= [body=]`, **[approval]**.
- `mail.delete account=A mailbox=M <≥1 criterion>`, **[approval]** move to Trash.
- `mail.move account=A mailbox=M dest=F <≥1 criterion>`, **[approval]** move to folder F.
- `mail.archive account=A [mailbox=INBOX] <≥1 criterion>`, **[approval]** Gmail removes `\Inbox` over IMAP (transparent); other accounts move to "Archive". For Gmail use THIS, not `mail.move dest="All Mail"` (no-op).
- `mail.flag account=A mailbox=M <≥1 criterion> [flag=true|false] [color=red|orange|yellow|green|blue|purple|gray]`, **[approval]**.
- `mail.junk account=A mailbox=M <≥1 criterion> [junk=true|false]`, **[approval]** mark/unmark spam.

**Criteria (AND-combined):** `from`, `to`, `before=YYYY-MM-DD`, `after`, `olderThan=Ndays`, `minSize=MB`, `maxSize=MB`, `subject` (exact), `subjectContains`, `status=unread|read`, `hasAttachment`. `from`/`to`/`subjectContains` are **case-insensitive substring** matches.

### Calendar (EventKit, iCloud-aware; AppleScript can't read iCloud reliably)
- `cal.add calendar= summary= [days=0] [hour=] [duration=60] [location=] [notes=] [url=]`, **[create]** create an event. `url` is a **free-form link back to a source**: a mail (`url="message://%3C<Message-ID>%3E"` opens it in Mail.app), a web page (`https://…`), a file (`file://…`). Pass it automatically when the event is created FROM something.
- `cal.update contains= [days=14] [title=] [location=] [notes=] [url=]`, **[create]** update the SINGLE matching event; **refuses on 0 or >1 match** (make `contains=` unique). `url=` attaches/links a source to an existing event (same free-form link as cal.add).
- `cal.delete contains= [days=14]`, **[approval]** delete the SINGLE matching event; refuses on 0 or >1 match.
- `cal.find` shows ` 🔗 <url>` on any event that carries a link, so you can see/dedupe existing links.

### Reminders / to-dos
List-level ops (lists / find / deleteList / clearCompleted) are **native EventKit** → they see EVERY list, including lists nested in groups/folders that AppleScript can't (the "Archived"-folder problem). Item-level ops (add / addList / renameList / complete / delete) are still **AppleScript** → they only reach TOP-LEVEL (ungrouped) lists. **Known gap:** `reminder.add list="<a grouped list>"` errors; migrating those to EventKit is a follow-up.
- `reminder.find [list=] [includeCompleted=true] [limit=50]`, EventKit. `list || todo|done || due || name`.
- `reminder.addList name=`, **[create]** create a list; no-op if it already exists. Use BEFORE `reminder.add list=…` (reminder.add errors on an unknown list, won't auto-create).
- `reminder.add name= [list=] [due=YYYY-MM-DD] [notes=]`, **[create]** default list unless `list=`. (`due` is date-only, no time-of-day; a 09:00 notification needs a harness change.)
- `reminder.renameList from= to=`, **[create]** rename a list. Reversible.
- `reminder.complete name= [list=] [complete=false]`, **[create]** complete/reopen by name substring.
- `reminder.delete name= [list=]`, **[approval]** delete reminders by name substring.
- `reminder.deleteList name=`, **[approval]** EventKit, delete a whole list + all its reminders (reaches grouped/archived lists). Preview shows the reminder count.
- `reminder.clearCompleted [list=]`, **[approval]** EventKit, delete ONLY completed reminders (one list or all); actives never touched. The right tool to purge history (reminder.delete by name would also hit active recurring items).

> Reminders **groups/folders** are not exposed by EventKit OR AppleScript. You can list every list flat, but you cannot tell which group a list belongs to. To act on "everything in the Archived folder", ask the human to name those lists.

### Notes
- `note.find ([name=] and/or [body=]) [limit=30]`, `folder || name || modified`.
- `note.add title= body=`, **[create]** `body` is **HTML** (`<b>`, `<i>`, `<br>`, `<ul><li>…`), NOT markdown; plain-text newlines → `<br>`.
- `note.open name=`, bring Notes.app to the front on the first matching note (UI-only, read).
- `note.update name= ([append=] safe additive HTML | [body=] HTML replace)`, **[create]** SINGLE match; refuses on 0 or >1.
- `note.delete name=`, **[approval]** → Recently Deleted (recoverable ~30 days). Keep `name=` specific.

> Apple Notes exposes no stable deep-link via AppleScript here. To point a calendar event at a note, either link the note's web/iCloud share URL if the user has one, or reference it by title; don't fabricate an `applenotes://` scheme.

### Contacts / Messaging / Files
- `contact.find ([query=] name and/or [email=]) [limit=20]`, `name || org || emails || phones`. Resolve a sender to a known contact.
- `contact.add (one of first=/last=/name=) [email=] [phone=] [org=]`, **[create]**.
- `imessage.send to=<phone|email> text=`, **[approval]** iMessage/SMS. NOTE: Messages scripting is version-sensitive; verify once before relying on it.
- `finder.reveal path=<POSIX path>`, reveal a file/folder in Finder (read-only, no file change).

### Photos
- `photo.list [from=YYYY-MM-DD] [to=YYYY-MM-DD]`, `UUID || date taken`, whole library by default. To find new photos, compare with an earlier list, not with dates: a photo that syncs late keeps its original date.
- `photo.export dir=<abs folder> [ids=<UUID,UUID>] or [from=YYYY-MM-DD] [to=YYYY-MM-DD] [size=1024]`, **[create]** copy the photos of whole days (default: yesterday) as downsized `<UUID>.jpg` files to look at. Screenshots and videos are skipped. Prints `UUID || date`.
- `photo.albumAdd album= ids=<UUID,UUID>`, **[create]** add to an album, created if missing. Photos are referenced, never copied.
- `photo.albumRename album= to=`, **[create]** rename an album. No Photos tool can delete anything.

### Automations (Alfos looper engine, local scheduled agents/scripts/tools)
The engine is built into Alfos (Swift + launchd, store `~/alfos/automations/<name>/`, helper binary `/Applications/Alfos.app/Contents/Helpers/alfos`), independent of policy/approval; the `auto.*` tools manage it. Runs fire via launchd even with Alfos closed. GUI: cockpit popup → Automations tab (run/pause/log) + Settings → Automations.
- `auto.list`, every automation: kind (agent|script|tool), schedule, last run/exit, running.
- `auto.log name= [lines=80]`, tail a run log.
- `auto.add name= (every=MIN | at=HH:MM | hours=8,12,16) + ONE of:`, **[destructive]** queues for approval in Guarded (the card shows the full command/prompt and the bypass flag), so tell the user it is awaiting approval in the cockpit
  - agent: `prompt=` `[client=claude|codex|agy|grok|vibe]` `[model=claude-sonnet-4-6]` `[effort=low|medium|high|xhigh|max]` `[background=true]` `[screen=N]`, **Sonnet minimum** (Haiku has no auto mode → unattended runs stall). Default = visible iTerm2 window; `background=true` = headless.
  - script (no LLM): `command=` `[notifyOnFail=true]`, deterministic shell work (build/deploy/sync); notifyOnFail emails the owner on non-zero exit.
  - tool: `tool=<harness tool id>` `[args="k=v k=v"]` `[notifyOnFail=true]`, a harness tool on a cadence; the run re-enters the policy like any agent call.
  - common: `[cwd=DIR]` `[disabled=true]`. Use `prompt-file=PATH` for long prompts.
- `auto.edit name= …`, **[destructive]** same args, queues for approval in Guarded (the card shows before and after for each changed field); name/kind fixed (rm + add to change).
- `auto.enable / auto.disable / auto.run name=`, **[create]** pause/resume/fire-now (run is detached; follow with auto.log).
- `auto.rm name=`, **[approval]** deletes the definition + launchd agent.

**Recipe for an autonomous agent loop:** `auto.add` writes the prompt (use `prompt-file=` for long missions) into `~/alfos/automations/<name>/AGENT.md` and sets `cwd` to that folder automatically. That AGENT.md IS the full instruction (mission, rules, format, anti-dup, Alfos commands). For a self-contained loop, put the whole mission in the prompt-file. If the loop operates on an existing project, pass `cwd=<project>` and keep the prompt a short trigger ("Read CLAUDE.md, then run your cycle: …") with the rules in that project's CLAUDE.md. Raise `effort=` on analysis/reasoning loops, default on mechanical ones.

**Memory and scheduling window (recommended for every new agent loop):**
- If you keep a notes vault, an automation's AGENT.md may read an index at start and write captures at the end.
- Schedule inside the open window **8h-18h** and avoid the edges (not 7h, not 18h): the laptop isn't 24/7, so a launchd `StartCalendarInterval` job at an edge gets deferred to next wake and fires out of dependency order.

**Exec facts:** the engine pipes `AGENT.md` into `claude --model X --permission-mode auto` (headless/background by default). Visible mode self-kills when done (exit 143/137 = normal completion). Loops email the owner via `alfos run mail.notify` (immediate, no approval). Store is `~/alfos/automations/`; editing an `AGENT.md` is picked up at the next run (no plist regen needed).

### Policy / learning (mail triage loop)
- `policy.observations`, condensed per-sender corpus (volume, unread, archived/deleted/replied). Empty ⇒ Learning off.
- `learning.refresh`, rebuild that corpus (mechanical COUNT/GROUP BY). No-op unless Learning enabled.
- `policy.propose tool=<exact|prefix.*> [decision=allow|deny|ask] [account=] [from=] [subjectContains=] [rationale=]`, propose a rule for the human to review (does NOT apply it). `allow`/`ask` are human-only. Always go through propose.

### Queue + journal + autonomy
- `alfos approvals`, list pending actions. `alfos audit [--limit N]`, recent actions.
- `alfos rule deny tool=<pat> [from=] [subjectContains=] …`, you MAY add a **deny** rule. `allow`/`ask` rules are human-only (use `policy.propose`).
- Autonomy slider (cockpit, Settings → Policy): **Panic** (everything waits), **Guarded** (creations run, destructive waits; the default), **YOLO** (all runs, audit-only). A `deny` rule blocks at every level, even YOLO. You can only LOWER autonomy from the CLI; raising it is human-only.

## General workflow (any surface)

1. **Discover** with the relevant discovery tool (don't guess account/list/folder names, wrong names just error).
2. **Read / dry-run** before mutating (`mail.audit`, `cal.find`, `reminder.find`, `note.find`).
3. **Act** with the right tool. Report the `pending` line (with `id=…`) and impact preview for queued actions; **trust the preview count over your own estimate** (substring `from=` catches variants).
4. **Wrap up**, tell the user to approve in the **Alfos cockpit** (menu bar). Approval is **human-only**; you cannot click it.

For linking things together (the cross-app sweet spot): when you create a calendar event from an email, pass `url="message://%3C<Message-ID>%3E"` so the event opens the source mail. Get the Message-ID from the mail read tools / archive path.

---

## Mail triage & cleanup (deep path)

This is the original, most-developed flow. Two modes, often combined:
- **Inbox triage**, go through new INBOX mail, classify, draft replies, clear the obvious.
- **Bulk cleanup**, find junk patterns across All Mail and queue criteria-based deletes to reclaim space.

There is no IMAP client, no message DB, no per-message triage state. The harness operates on **criteria** and journals every call. Dedup is natural: handled mail is deleted/moved out of the inbox, so it won't resurface.

### 1. Discover accounts + mailboxes
`alfos run mail.accounts` first. Gmail mailbox names are **localized** (FR account → `Tous les messages` = All Mail, `Corbeille` = Trash, `Spam`, `Brouillons` = Drafts, `Messages envoyés` = Sent). Use the exact names it reports. They are data, not something to translate.

### 2. Choose scope
- **"check my inbox" / "triage my inbox" / "check inbox"** → **ALL accounts**, INBOX mailbox on each. Run `mail.headers` in parallel across every account returned by `mail.accounts`. Never query just one account unless the user explicitly names it.
- "clean up / reclaim space / too many emails" → All Mail (e.g. `Tous les messages`).

### 3a. Inbox triage path
1. `mail.headers account=A mailbox=INBOX limit=50`, **repeat for every account** (run in parallel).
2. Classify each message by sender/subject. See `references/classification.md`.
3. For "delete by past pattern", check `alfos audit --limit 100` for prior deletes of the same sender (3+ = a pattern worth auto-deleting).
4. Present **one** grouped plan, then **one** `AskUserQuestion`: *Approve all auto + walk ambiguous* / *Only auto-delete* / *Only auto-archive* / *Ambiguous only*.
5. Enqueue the approved buckets by criteria (§4).
6. Draft replies for response-required (§5).

### 3b. Bulk cleanup path
1. Rank bulk senders with a read-only aggregation in the shell (fast, exact; this is the one sanctioned raw-osascript read):
   ```bash
   osascript -e 'tell application "Mail"
     set mb to (first mailbox of (first account whose name is "Work") whose name is "Tous les messages")
     set AppleScript'"'"'s text item delimiters to linefeed
     return (sender of (every message of mb)) as string
   end tell' | sort | uniq -c | sort -rn | head -30
   ```
2. Categorize: **junk** (promos, delivery/tracking, automated notifications) vs **keep** (real people, financial/receipts/invoices, your own sent mail). Default purchase/payment records to keep unless told otherwise.
3. Confirm buckets **and age thresholds** with an `AskUserQuestion` (multiSelect). Bulk deletes are large, so let the user scope them.
4. Queue one `mail.delete` per bucket with the agreed criteria.

### 4. Enqueue (criteria-based)
- Whole sender: `mail.delete account=A mailbox=M from="<sender substring>" [olderThan=N]`.
- One specific message: narrow with `from` + `subject` (exact) + optionally `before`.
- Archive instead of delete: `mail.archive account=A mailbox=INBOX from=…`.

Each queued call prints a `pending` line with `id=…` and an `impact: N message(s), X MB` preview computed on the real mailbox. **Report those previews.**

### 5. Draft replies
1. Load content: `mail.body account=A mailbox=INBOX subjectContains="<unique words>" [from=…]`.
2. Draft per `references/drafting.md`, no em dashes, match the source language, no AI phrasing, concise. **Lay it out as a real email**: greeting line, blank line, short body paragraphs, closing first-name line. Pass real `\n` breaks in `body=`.
3. **Use `mail.reply`** (or `mail.replyAll`). It threads (In-Reply-To/References) and quotes the original, and queues for approval. `mail.draft` only for a Mail.app draft the user sends themselves; `mail.send` only for a brand-new message.
4. Show the drafted text, iterate, then queue it. The human can **View email** / **Open in Mail** before approving.

### 6. Propose rules (when Learning is on)
1. `policy.observations`, empty output ⇒ Learning off; skip.
2. Spot **stable** patterns only (e.g. a newsletter archived 40/47, never replied → safe auto-archive candidate). Don't over-propose on thin data.
3. `policy.propose tool=mail.archive from="<sender>" decision=allow rationale="archived 40/47, never replied"`, lands in the cockpit (Settings → Policy → Proposals); the human Applies or Dismisses.

### 7. Wrap up
- Summarize what was queued (ids + impacts) and what was drafted.
- Tell the user to approve in the **Alfos cockpit** (menu bar). Approval is human-only.

## Tone constraints (every draft)
- No em dashes. Use commas, short sentences, or parentheses.
- Match the language of the source message (French → French, English → English).
- No AI-sounding phrasing ("I hope this email finds you well", "N'hésitez pas à", etc.).
- Concise: get to the point in the first sentence.
- See `references/drafting.md` for sign-off handling and examples.

## What Alfos does NOT do
- It does not bypass approval. Every delete / move / send / destructive action queues in the cockpit and the user approves there.
- It does not touch mailboxes/lists/folders other than the one in scope unless explicitly asked.
- It does not change mail read state (`\Seen`).
- It does not create **server-side** (IMAP) rules. Alfos's rules are *local policy* (allow/deny/ask) enforced by the harness and set in the cockpit. They gate the harness's own actions and do not install filters in Gmail/Mail.app.
