# Reply drafting guidelines

Applied during step 6 of the `/mail` workflow. Read fully before drafting any reply.

## Hard rules

1. **No long dashes (em or en) anywhere.** Use commas, parentheses, two sentences, or a colon.
2. **No formal sign-off.** Never write "Best regards", "Cordialement", "Bien à vous". The Alfos harness does **not** auto-append a signature. Because the recommended path is `mail.draft` → the user sends from Mail.app, **Mail.app applies their configured signature on send**, so still end the body with the closing sentence and stop. A light first-name line is fine only if the user asks for it.
3. **Match the language of the source message.** Reply in French if the original is French. Reply in English if the original is English. Mixed-language threads: match the user's last reply in the thread.
4. **No AI phrasing.** Cut: "I hope this email finds you well", "I wanted to reach out", "Thank you for your patience", "Please don't hesitate to", "Looking forward to hearing from you" (and FR equivalents: "J'espère que ce message vous trouve bien", "N'hésitez pas à").
5. **Get to the point in the first sentence.** No throat-clearing.

## Tone

- Conversational and warm, but professional. Like talking to a colleague, not addressing a board.
- Direct: state the answer, the question, or the decision up front.
- Concise: typically 2 to 5 sentences. If longer, ask the user before sending.
- First person, active voice. Avoid passive ("it has been decided" → "j'ai décidé").

## Structure & formatting (always lay the message out)

A reply is a real email, not a one-line blob. Always format it:

```
<Greeting + first name>,

<answer or acknowledgement>. <context or follow-up>.

<concrete next step or question, if any>.

<closing, first name>
```

Rules:
- **Greeting line** (`Hi Michael,` / `Bonjour Michael,`) on its own line, then a blank line. Skip the greeting only inside a tight back-and-forth thread where both sides already dropped it.
- **Body in short paragraphs**, separated by **blank lines**, one idea per paragraph. Don't run everything into a single sentence.
- **Closing line** with the first name (`<UserFirstName>`) on its own line, since the harness appends no signature (when sent via `mail.draft` from Mail.app, Mail's signature is added on top, still fine).
- When calling `alfos run mail.draft` / `mail.send`, put **real line breaks** in the `body=` value (e.g. a shell `$'…\n\n…'` string). The harness preserves `\n`, so the recipient sees the paragraphs. Never send one wrapped line.

Example of the SAME content, badly vs well formatted:

Bad (run-on, no greeting, no closing):
```
Thanks for the review. The listing is paid, so I'll pass. Please remove my submission and delete my email address from your records.
```

Good (laid out):
```
Hi Michael,

Thanks for the review. The listing is paid, so I'll pass on it.

Please remove my submission and delete my email address from your records.

<UserFirstName>
```

## Examples

**Source (FR):** "Salut, est-ce que tu serais dispo mardi 14h pour faire le point sur le projet?"

**Good draft:**
```
Salut Marie,

Oui, 14h mardi ça marche. Je t'envoie un lien Meet juste avant.
```

**Bad draft (too AI-sounding, em dash, sign-off):**
```
Bonjour Marie,

J'espère que tu vas bien. Oui, je serais ravi de faire le point avec toi mardi à 14h. N'hésite pas à me confirmer le lien de la réunion.

Cordialement,
<UserFirstName>
```

---

**Source (EN):** "Hey, can you send over the latest version of the product docs?"

**Good draft:**
```
Sure, I'll send them over today. Anything specific you want me to highlight, or the full doc?
```

**Bad draft:**
```
Hi,

Thank you for reaching out. I hope you're doing well. I'd be happy to send over the latest version of the product documentation. Please let me know if you have any specific sections you'd like me to focus on.

Best regards,
<UserFirstName>
```

## Threading

Use **`mail.reply` / `mail.replyAll`** for replies. They go through Mail's native reply verb, so the recipient, `Re:` subject, and `In-Reply-To`/`References` headers are all set and the message threads correctly into the conversation. The harness builds the quoted original beneath your text.

`mail.send` / `mail.draft` create **standalone, non-threaded** messages. Use them only for brand-new mail, never for a reply. Note `mail.reply` sends directly on approval (no Mail.app signature is appended), so include your closing first-name line in the body per the formatting rules above.

## When to NOT auto-send

Prefer `mail.draft` (user reviews + sends) over `mail.send` by default. Add an explicit extra confirmation, and never use `mail.send` without it, when:

- The reply commits the user to a meeting, deadline, payment, or external promise.
- The original message contains sensitive content (legal, HR, financial figures).
- The recipient is unknown (no prior thread, no entry in the user's address book).

In those cases, draft as usual but explicitly tell the user "this commits you to X. Please double-check before approving" before queuing `mail.send` (which still requires cockpit approval).
