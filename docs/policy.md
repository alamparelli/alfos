# Alfos - Policy & Rules (system A)

> Design doc for the action policy. It describes the slider (global autonomy
> posture), the rules layer (exceptions), the opt-in learning loop and the
> human-only boundaries.

## Why

The original gate is **binary**: approve every destructive action, or YOLO
(everything passes). That is unusable day to day. System A replaces it with
**graduated, learned, bounded and explainable autonomy**. This is the product,
not a feature: the policy layer is what keeps an agent's actions bounded, explainable and reversible.

Non-negotiable principle: **Alfos has no intelligence.** It is a harness
(OSAScript + rules engine + audit). The **judgment engine is the LLM**
(BYOK / Apple Intelligence, which Alfos never pays for). Alfos *counts and
exposes*; the LLM *interprets and proposes*.

---

## 1. The slider (global autonomy posture)

Three positions, a progression of trust. Moving to the right is human-only
(like the former YOLO toggle). It lives in `HarnessConfig` (`autonomyMode`,
replacing the `yoloMode` bool). **Default = Guarded.** Migration from the
existing setting: `yoloMode:true -> yolo`, `false -> guarded`. This **preserves
the previous UX exactly** (creations are automatic, destructive actions are
gated), with Panic becoming the opt-in strict lock.

```
PANIC ───────────── GUARDED ───────────── YOLO
 every effect asks   allow rules active     everything auto
```

### Action taxonomy (to be tagged on each `Tool`)

The slider operates on the **effect** of an action, not on the current
`destructive` flag (which is only the irreversible subset).

| Class | Tools | Panic | Guarded | YOLO |
|-------|-------|:-----:|:-------:|:----:|
| **read** (no effect) | accounts, headers, audit, search, body, find, list, cal.find, finder.reveal | auto | auto | auto |
| **effect - create/update** (currently auto) | draft, note.add, reminder.add/complete, cal.add/update, contact.add | **ask** | **auto** (no approval) | auto |
| **effect - destructive** | delete, move, send, reply, forward, archive, flag, junk, cal.delete, reminder.delete, imessage.send | ask | ask unless an `allow` rule matches | auto |

> **Decided**: in Guarded, create/update runs **automatically without approval**
> (no rule needed); only destructive actions ask (unless `allow`). The **3
> classes therefore each have a distinct behavior**: the taxonomy is not just
> documentation.

**Warning, change**: today, creations (note.add, reminder.add, ...) are
`destructive:false`, so they execute directly. Panic wants them **gated**.

**Modeling (decided)**: a single boolean cannot express 3 buckets. We
**replace `destructive: Bool` with a 3-case enum** on `Tool`:
```swift
enum Effect { case read, create, destructive }   // replaces destructive: Bool
```
Each tool declares **one** case; the gate reads `tool.effect`. The former
`destructive == true` is equivalent to the `.destructive` case (nothing is
lost). Sites to touch: ~31 declarations + **3 usages** (`HarnessRunner:54` gate,
`:71` audit context, `AlfosCLI:68` display). *(No two crossed flags `effect` +
`destructive`: a single concept.)*

---

## 2. Two layers: slider (default) + rules (exceptions)

The slider alone is not enough. The final decision = **deny-floor -> rules ->
slider default**.

| Mode | deny rules | allow rules | create/update default | destructive default |
|------|:----------:|:-----------:|:---------------------:|:-------------------:|
| Panic | absolute | suspended | ask | ask |
| Guarded | absolute | active | **auto** | ask |
| YOLO | absolute | (moot) | auto | auto |

*(reads are always auto, unless an explicit deny rule applies.)*

- **deny-floor = absolute, at ALL positions, even YOLO.** *"Never delete
  anything from my accountant"* holds even in YOLO. That is what makes YOLO
  acceptable.
- **allow rules are active only in Guarded** (suspended in Panic).
- **Reads** are auto everywhere (a deny rule can still block a read, for
  example "never read this account": supported but rare).

### Rule schema (strawman)

```jsonc
{
  "id": "...",
  "enabled": true,
  "scope": { "account": "J.DOE" },            // optional, otherwise all accounts
  "match": {                                  // criteria = those of the harness
    "tool": "mail.archive",                   // exact or prefix "mail.*"
    "from": "news.example.com"                // + subjectContains, etc.
  },
  "decision": "allow",                        // allow | deny | ask
  "source": "learned",                        // user | learned
  "createdAt": "..."
}
```

**Precedence**: any matching `deny` -> deny. Otherwise the most specific
matching `allow` -> allow. Otherwise the slider default. Creating/enabling an
`allow` is human-only. The `dailyMutationCap` ceiling (already wired in
`AuditDB`) bounds auto-approvals per rule per day, so nothing runs away.

### Insertion point (a single one)

`HarnessRunner.run`, before the current gate:
```
decision = ActionPolicy.evaluate(tool, args, mode, rules)
  .deny  -> refuse + audit("denied", "rule:<id>")
  .allow -> execute + audit("executed", "rule:<id>")   (counts toward dailyMutationCap)
  .ask   -> queue (current behavior)
```
The same policy applies to the cockpit, CLI, MCP and third-party agents, so
there is **one policy everywhere**: an external agent can never exceed your
rules.

---

## 3. Learning (checkbox, decoupled from the slider)

> *"Do you want Alfos to suggest actions/rules so the model can learn?"* -
> opt-in, independent of the slider.

**Insight**: **Panic + Learning = the on-ramp.** You approve everything by hand
while Alfos observes and proposes rules, so you accumulate rules, then you move
to Guarded where they apply automatically.

### The corpus: consented, audited, condensed, stored

```
Learning unchecked -> Alfos collects nothing. The LLM would have to fetch everything by hand.
Learning checked   -> Alfos collects and condenses (mail first, then cal/reminders),
                      stores a corpus, and EVERY collection is an AUDITED action.
```

- **Consented**: the checkbox is the consent. Unchecked = no automatic
  collection.
- **Audited**: even collection for learning goes through the audit
  (`learning.refresh: scanned 1240 mails / 6 mailboxes`). The collection itself
  is transparent: that is the moat.
- **Condensed = MECHANICAL, not a summary.** Summarizing is judgment, which is
  intelligence, which is forbidden in Alfos. The corpus = `COUNT` / `GROUP BY` /
  top-N. Alfos **counts**, the LLM **interprets**.
- **Stored** (a `profiles` table / a new table) so the LLM has it directly
  without 50 `mail.search` calls, which **saves tokens** (the engine only pays
  for the interpretation).

### Corpus content: **metadata + behavior** (decided)

No message content. Only mechanical aggregates:
- per sender: volume, unread count, folder(s), **plus your past actions**
  (archived N times, deleted N times, replied N times, taken from the audit).
- distributions per folder/label, top-N senders, read/unread ratios.

> Example corpus line: `newsletter@news.example.com | 47 mails | archived 40 /
> deleted 5 / replied 0 | folder: INBOX`. The LLM infers "newsletter that is
> auto-archived, propose allow". Alfos never qualifies.

---

## 4. The 3 connection points (tools to create)

1. **`learning.refresh`** (effect, audited): Alfos (re)builds the condensed
   corpus from mail/cal/reminders. Only runs if Learning is checked.
   **Triggered periodically** (cockpit timer, about once a day) and on demand
   (LLM).
2. **`policy.observations`** (read, cheap): returns the condensed corpus to the
   LLM. Empty if Learning is unchecked.
3. **`policy.propose`** (effect, **human-only to apply**): the LLM emits a
   candidate rule, which goes into a **rule proposals** queue in the cockpit;
   the human validates it, and it is written to the `rules` table.
4. **Instructions** (in the /mail skill): *"after triage, read
   policy.observations, spot stable patterns, propose rules via
   policy.propose."* = "receiving the right instructions".

---

## 5. Storage

- `HarnessConfig` (`config.json` file, not the DB): `autonomyMode`
  (panic|guarded|yolo, **default guarded**), `learningEnabled` (bool).
- `rules`: **table to CREATE in A.2.** Correction: it **no longer exists**. The
  `rules` table was dropped at the OSAScript pivot (`AlfosDB.swift:4-8`; the
  migrator only registers `audit` + `app_state`). Same for `profiles`.
- learning corpus: **new dedicated table in A.3** (e.g. `learning_corpus`),
  **not** `profiles` (dropped, and the name was confusing next to the old
  MailboxProfile).
- `audit` (`alfos.sqlite`, already hardened): observation substrate and
  traceability. Warning: `dailyMutationCap` is **not** "wired": only
  `AuditDB.countMutationsToday()` exists (never called), and it filters
  `outcome='auto_approved' AND reason='rule_llm_trust'`. A.2 must **align the
  audit string contract** (the §2 insertion writes `("executed", "rule:<id>")`,
  which would not be counted as is) and wire the call.

---

## 6. Security / human-only

Human-only (like enabling YOLO today: the agent can only *reduce* its own
autonomy):
- moving the slider to the right (Guarded, YOLO),
- checking Learning,
- **applying** an `allow` rule (*proposing* one is OK for the agent).

`deny` is always safe (the agent can add them). `dailyMutationCap` bounds
auto-approvals.

---

## 7. Phasing

1. **A.1** (SPM + Xcode build green, migration and ratchet verified).
   `Effect {read, create, destructive}` enum on `Tool` (replaces
   `destructive: Bool`) + 3-position slider in `HarnessConfig` (`autonomyMode`,
   default guarded, migration from `yoloMode`) + `ActionPolicy.evaluate` (slider
   only; the deny branch exists in code but the rule set is **empty** until A.2
   creates the table, so the deny-floor is a no-op seam in A.1) wired into
   `HarnessRunner`. Cockpit: the slider replaces the YOLO toggle, **tab
   `Guardrails` -> `Policy`** (`SettingsWindow.swift:12`, `GuardrailsPane` ->
   `PolicyPane`). From A.1, Guarded is **useful without any rule**: create/update
   auto, destructive -> ask.
2. **A.2** (a: engine + CLI + 12 tests, commit `c17721a`; b: cockpit UI).
   `policy_rules` table + `ActionPolicy.evaluate` (deny-floor -> rules ->
   slider) + `dailyMutationCap` + CLI (`rules`/`rule deny`, allow is human-only)
   + Rules section in the Policy pane (create allow/deny/ask, toggle, delete).
3. **A.3**: opt-in Learning (`HarnessConfig.learningEnabled`) +
   `learning.refresh` (mechanical CorpusBuilder: INBOX aggregates per sender +
   behavior taken from the audit) + `learning_corpus` table +
   `policy.observations` + Learning section in Policy + **periodic timer**
   (about once a day) + revocation = corpus purge.
4. **A.4**: `policy.propose` (the agent proposes, never applies) +
   `rule_proposals` table + Proposals section in Policy (Apply -> creates the
   rule / Dismiss). `/mail` skill instruction wired in.
5. **B**: recurring job scheduler (`ScheduledJob` + `scheduled_jobs` table +
   Automations tab). The cockpit fires due jobs via `HarnessRunner`
   (actor=scheduler), so they **go back through the entire policy** (a
   destructive job still queues). Verified end to end. `jobs` CLI (read-only).

---

## 8. Open questions / edge cases

- **Corpus cadence**: **periodic (decided).** `learning.refresh` runs on a timer
  in the cockpit (the app already has a `Timer.scheduledTimer` at
  `AlfosAppMain:132`), default about once a day, **only if Learning is
  checked**, every run audited. A simple timer, **distinct from B's action
  *scheduler*** (which re-emits actions that go back through A). So the
  periodic refresh holds **from A.3**. It stays configurable and can be
  triggered by hand by the LLM.
- **Rule scope**: per account vs global. The schema supports `scope.account`;
  default = all. Global slider for v1 (per-account = future).
- **Revoking Learning**: unchecking -> do we delete the stored corpus? (yes by
  default, to respect consent).
- **Rule conflicts**: deny always wins; among allows, the most specific.
- **The old design [[rules-engine-architecture]]** (FTS5 + vec, message
  database) is **dead** here: the OSAScript harness has no message database.
  This doc replaces it.
