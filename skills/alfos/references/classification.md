# Classification heuristics

Used during step 2 of the `/mail` workflow to bucket each message.

## Automated (default: delete)

Signals (any one is enough):

- `From` address matches `noreply-dmarc-support@`, `mailer-daemon@`, `postmaster@`, `noreply@`, `no-reply@`, `do-not-reply@`, `notifications@`, `bounce@`.
- Subject starts with `Report domain:`, `Delivery Status Notification`, `Mail Delivery Subsystem`, `Undelivered`, `[DMARC]`.
- Body is structured machine output (XML report, base64 attachment, SPF/DKIM trace).

## Newsletter (default: archive, delete on past pattern)

Signals:

- Sender domain ∈ {`substack.com`, `mailchi.mp`, `mailchimp.com`, `convertkit.com`, `beehiiv.com`, `ghost.io`, `buttondown.email`, `revue.co`}.
- `List-Unsubscribe` / "unsubscribe" / "se désabonner" wording in the body (check via `alfos run mail.body` if borderline).
- Known marketing/product senders: `developer@*` from platform vendors, `hello@*` from SaaS products, `*@news.*`, `*@updates.*`, `*@marketing.*`.
- Subject contains promotional patterns: `% off`, `last chance`, `webinar`, `whitepaper`, `now in beta`, `launch`, `roadmap update`, weekly digest formatting.

If `alfos audit --limit 100` shows the same sender deleted 3+ times in recent history → upgrade to delete.

## Response-required (default: draft reply)

Signals (usually need 2+ to be confident):

- `From` is a personal address (not a no-reply, not a list).
- `To` field contains the user's own address (not bcc'd as part of a list).
- Body contains a direct question (`?`, "could you", "pourrais-tu", "do you have", "quand", "when"), a request, or expects acknowledgement.
- Mentions a deadline, meeting, decision.
- Recent thread (`References` header shows ongoing conversation with the user).

Known correspondents (treat as response-required unless obviously transactional): active clients and collaborators, anyone in user's reply history.

## Ambiguous (default: ask)

Everything else:

- One-shot transactional mail (receipts, calendar invites, GitHub notifications) where the user's preference is unclear.
- Senders the user has never interacted with and that don't fit newsletter/automated patterns.
- Internal product notifications that might be actionable (e.g., `someone shared a doc with you`).

When in doubt, bucket as ambiguous rather than guessing: the cost of asking is low, the cost of an unwanted delete is high.

## Edge cases

- **Calendar invites** (`.ics` attachment, `Content-Type: text/calendar`): always ambiguous, never auto-archive.
- **GitHub notifications** (sender `notifications@*` from GitHub): newsletter bucket unless the subject is `[security]` or contains the user's username in a mention.
- **Apple / Google security alerts** (sender addresses such as `appleid@*` or `no-reply@accounts.*`): ambiguous → surface to user even though sender is no-reply.
- **Receipts and invoices** (`receipts@`, `billing@`, `invoice@`, subject contains `receipt`, `invoice`, `facture`): ambiguous by default unless user has a clear filing pattern in past actions.
