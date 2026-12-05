# Security Policy

## Supported versions

Only the latest release of Alfos receives security fixes.

| Version        | Supported |
|----------------|-----------|
| latest release | yes       |
| older          | no        |

## Reporting a vulnerability

Report a vulnerability privately through the GitHub security advisory form:
https://github.com/alamparelli/alfos/security/advisories/new

Do not open a public issue, pull request or discussion for a suspected
vulnerability.

Include as much of the following as you can:

- The Alfos version and the macOS version
- The agent client you used (for example Claude Code, Codex, or the cockpit)
- The tool call involved, with its arguments (remove personal data first)
- Steps to reproduce
- The impact you observed or expect

## Scope

In scope:

- A bypass of the approval queue, of deny rules or of the autonomy setting
  through Alfos tools.
- A mismatch between what the approval card shows and what executes.
- Audit log tampering through Alfos itself.
- Local data leaks caused by Alfos (cache, logs, pasteboard).

Out of scope:

- Same-user processes editing `~/alfos` directly. See
  [docs/threat-model.md](docs/threat-model.md), section 5.
- macOS TCC and privacy prompts.
- The LLM provider.
- Social engineering of the user.

## Response

- We acknowledge a report within 7 days.
- When a report is confirmed, the fix ships in the next release.
- If you want credit, we name you in the CHANGELOG. Tell us how you want to be
  named, or say so if you prefer to stay anonymous.

## No bounty

This is a volunteer-maintained project; there is no bug bounty.
