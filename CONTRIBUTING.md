# Contributing to Alfos

Thanks for looking at Alfos. This file explains what to expect from the project and how a change gets merged.

## Welcome and expectations

Alfos has a single maintainer. Issues and pull requests are triaged on a best-effort basis, once a week. The maintainer gives the project roughly 4 hours per week, so response times vary and a reply can take a week or longer. Keep that in mind before you ping or reopen a thread.

Before you change the policy, approval, audit or automation code, read `docs/architecture.md` and `docs/threat-model.md`.

## Non-goals

These are out of scope, and pull requests for them will be closed:

- A Windows or Linux port. Alfos targets macOS only.
- A cloud or hosted component. Alfos runs on the user's Mac.
- Support for a new app without a tool pull request. Adding an app means adding tools that follow the existing tool pattern, in the same change. A request for an app with no tool attached is not enough.

## How to contribute

- Bugs: open an issue with the bug report issue template. Include the Alfos version, your macOS version and the steps to reproduce.
- Features: open an issue first and describe the problem. Wait for agreement on the direction before you write code, so you do not spend time on a change that will not be merged.
- Small fixes and documentation: open a pull request directly. A typo, a clearer sentence or a one-function bug fix does not need an issue first.

Pull requests:

- Link the issue that the pull request resolves, if there is one.
- Describe what changed and why, and list the commands you ran to verify it.
- Keep each pull request to one logical change. Put unrelated fixes in separate pull requests.
- Expect review comments. The maintainer may ask for a smaller change before merging.

## Development setup

Requirements:

- macOS 14 or later.
- The Xcode version pinned in `.github/workflows/ci.yml`. Other versions may work but are not tested.

Build and test:

- `swift build` builds the core library, the `alfos` CLI and the `alfos-mcp` shim.
- `scripts/test.sh` runs the tests. Use it instead of a bare `swift test`. On the current toolchain, a bare `swift test` fails to link with "library 'Testing' not found". SPM's generated test runner references Swift Testing even for XCTest suites, and a bare `swift test` does not add the platform's Frameworks search path, where `Testing.framework` lives. The wrapper adds that path. Extra arguments are forwarded, for example `scripts/test.sh --filter ActionPolicyTests`.
- `xcodebuild -scheme Alfos build CODE_SIGNING_ALLOWED=NO` builds the menu-bar app. Disabling signing means you need no Developer ID certificate.

Before you open a pull request, both checks must pass:

- `scripts/verify-clean-clone.sh` verifies the tree from a clean clone.
- `scripts/check-no-personal-data.sh` checks the change for personal data.

## Commit style

- Use the imperative mood and a short subject line, about 72 characters or fewer.
- A type prefix is optional: `feat`, `fix`, `docs` or `refactor`, for example `fix: reject empty approval ids`.
- One logical change per commit.
- When the reason for a change is not obvious from the subject, add a body paragraph that explains it.
- Do not use em dashes or en dashes anywhere in the repository: not in code, comments, documentation or commit messages. Use commas, colons, parentheses or separate sentences instead.

## Public API stability

Three things are a contract with the agents that call Alfos:

- The tool ids, such as `auto.add`.
- Their argument names.
- The approval-queue file format.

Changes to any of these need an issue first and an entry in `CHANGELOG.md`. Everything else may change between minor versions.

## Licensing

Alfos is released under the MIT License (see `LICENSE`). There is no Contributor License Agreement. By submitting a contribution, you agree that it is licensed under the project license, and you certify, in the spirit of the Developer Certificate of Origin, that you wrote it or have the right to submit it. No sign-off tooling is required.

## Fork identity checklist

The name "Alfos", the application icon and the bundle identifiers are reserved by the trademark policy in `TRADEMARKS.md`, which is not covered by the MIT License. Contributions to the upstream project need no rename. A redistributed fork must change:

1. The name and the application icon.
2. The bundle identifiers.
3. The App Group identifier.
4. The launchd label prefix.
5. The Sparkle feed URL.
6. The EdDSA public key used to verify Sparkle updates.

Private builds that you do not redistribute need no rename.

## Code of conduct

Participation is governed by the [Code of Conduct](CODE_OF_CONDUCT.md).

## Security

Do not file public issues for security vulnerabilities. Follow the process in [SECURITY.md](SECURITY.md).
