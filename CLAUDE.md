# Alfos

Alfos is an auditable agent harness for macOS: tool registry, policy gate, approval queue and audit log, shared by the CLI, the MCP server and the menu-bar app.
Read `.claude/ARCHMAP.md` before exploring the code.

## Targets
- `AlfosCore`: library with all harness logic (`Sources/AlfosCore`, SwiftPM).
- `alfos`: CLI (`Sources/AlfosCLI`).
- `alfos-mcp`: MCP server (`Sources/AlfosMCP`).
- `Alfos`: SwiftUI menu-bar app (`Alfos.xcodeproj`). Its target uses synchronized folder groups, so new files under `Sources/` are picked up automatically. Never hand-edit `project.pbxproj` to add files.

## Build and test
- `swift build` builds the core, CLI and MCP targets.
- `scripts/test.sh` runs the tests. Never bare `swift test`: on this toolchain it fails to link Swift Testing ("library 'Testing' not found"), and the script adds the framework search path.
- `xcodebuild -scheme Alfos -configuration Debug build` builds the app.

## Conventions
- Imperative commit subjects. English everywhere. No long dashes (U+2014, U+2013) in any file.
- Tool ids and the pending-queue format are a public contract.
- Before a PR: `scripts/check-no-personal-data.sh` and `scripts/verify-clean-clone.sh`.

## Identifiers
- Bundle ids: `be.obsidian-it.alf` (app), `be.obsidian-it.alf.cli`, `be.obsidian-it.alf.mcp`. Three separate TCC identities.
- Data dir `~/alfos` (override with `ALFOS_HOME`). launchd label prefix `be.obsidian-it.alf.looper`.
