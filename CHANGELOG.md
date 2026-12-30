# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.5.0] - 2026-12-30

### Added

- Photos tools: `photo.list` lists photos, `photo.export` copies chosen photos or those of given days as downsized JPEGs, `photo.albumAdd` adds photos to an album, `photo.albumRename` renames one. None of them can edit or delete a photo. macOS asks for Photos access on first use.
- Mistral Vibe as an agent client for automations (`client=vibe`), with extra directories and a reasoning level. Unless bypass is turned on for the automation, Vibe runs under its smart-approve policy, even if its own configuration skips permissions.

### Changed

- The default model of an automation now follows its client. Codex, Antigravity and Grok automations created without a model no longer receive a Claude model name.

### Fixed

- The output of print-only clients (Antigravity, Vibe) is now kept in the automation log.

## [0.4.1] - 2026-12-05

### Changed

- GRDB updated from 6.29.3 to 7.12.1. No change to the database format.

## [0.4.0] - 2026-12-05

### Added

- Open source under the MIT license.
- GitHub Releases as the distribution channel and Sparkle feed.
- Bundled skills.
- CI.
- `alfos uninstall` command.
- "Install command line tool" button.
- Approval integrity check: queued actions are verified at approval time.
- Threat model and troubleshooting documentation.

### Changed

- Default autonomy mode renamed from Copilote to Guarded. Configurations with the old value still load.
- The launchd label prefix is migrated automatically at first launch.
- Support goes through GitHub Issues.
- Unattended bypass flags for automations are now an explicit per-automation opt-in.

### Fixed

- `note.delete` and `reminder.delete` reported success after approval but deleted nothing (`OK deleted 0`). They now resolve matches to stable item ids and fail loudly when a delete fails.

### Security

- Creating or editing an automation now requires approval in Guarded. `auto.add` and `auto.edit` were create-effect, so an agent could schedule an unattended script or set the bypass flag without approval. The approval card now shows the full definition (the complete command or prompt, and the bypass flag).

### Removed

- Pro tier.
- License activation.
- Automation cap.
- Backend dependency.
- Gemini CLI from the Connect pane (obsolete). `alfos uninstall` still removes an existing entry.
- Migration from the pre-0.3.4 data layout (Application Support and ~/.looper); upgrade from 0.3.4 or later.

Earlier versions were developed privately.
