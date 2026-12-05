# Trademark Policy

The name "Alfos" and the Alfos application icon are reserved by Obsidian IT Consulting SRL. They are not covered by the MIT License that applies to the source code.

Reserved items:

- The name "Alfos".
- The application icon in `Sources/AlfosApp/Assets.xcassets/AppIcon.appiconset`.

## Redistributed forks

If you redistribute a modified version of Alfos, you must change:

1. The name and the application icon.
2. The bundle identifiers: `be.obsidian-it.alf`, `be.obsidian-it.alf.cli` and `be.obsidian-it.alf.mcp`.
3. The App Group identifier.
4. The launchd label prefix `be.obsidian-it.alf.looper`.
5. The Sparkle feed URL.
6. The EdDSA public key used to verify Sparkle updates.

## Official builds

Official builds are signed by Obsidian IT Consulting and published only at github.com/alamparelli/alfos. A build from any other source is not an official build, even if it uses the Alfos name or icon.

## Private builds

Builds that you use privately and do not redistribute need no rename.

## Contributions

Contributions to the upstream project are welcome. They do not require any rename, and they are licensed under the MIT License like the rest of the code.
