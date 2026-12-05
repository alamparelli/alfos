# Troubleshooting

Fixes for the problems people hit most often when installing and running Alfos
0.4.0. Bundle ids used below, as shipped:

| Binary | Bundle id |
|--------|-----------|
| `Alfos.app` (menu-bar cockpit) | `be.obsidian-it.alf` |
| `alfos` (CLI) | `be.obsidian-it.alf.cli` |
| `alfos-mcp` (MCP server shim) | `be.obsidian-it.alf.mcp` |

## Automation prompts appear three times

**Symptom.** macOS asks "Alfos wants to control Mail" (then Calendar, Notes, and
so on) once for the app, again for the CLI, and again for the MCP shim. Granting
it in one place does not stop the other prompts.

**Cause.** macOS keys a privacy (TCC) grant on the binary that is responsible
for the request. The app, the `alfos` CLI and the `alfos-mcp` shim each have
their own bundle id, so each has its own Automation, Calendar and Reminders
grants. This is deliberate: a scheduled automation runs through launchd as
`alfos`, so the grant that matters for unattended runs is the CLI's, not the
app's. The grants are stable across app updates as long as the signing identity
and bundle ids do not change.

**Fix.** Answer each prompt once. To see what is granted, open System Settings >
Privacy & Security > Automation: each binary that has asked appears as a row
with a toggle per target app (Mail, Calendar, Reminders, Contacts, Notes,
Messages, Finder, System Events). To see the CLI identity from a terminal and to
trigger all its prompts in one pass:

```sh
alfos permissions
alfos bootstrap-permissions
```

`alfos permissions` never prompts. Run from a terminal, it reports the
terminal's grants rather than the CLI's, so prefer the cockpit's "Set up access"
button, which launches the CLI as its own responsible process.

## Resetting a stuck Automation grant

**Symptom.** A toggle is off or missing in Settings > Privacy & Security >
Automation, no prompt ever reappears, or a grant looks on but calls still fail.

**Cause.** macOS remembers a denial and does not ask again. A changed signing
identity can also leave a stale entry behind.

**Fix.** Reset the Apple Events grants of the binary that is stuck, then trigger
the action again so the prompt returns. Quit the process first.

```sh
tccutil reset AppleEvents be.obsidian-it.alf.cli    # alfos CLI
tccutil reset AppleEvents be.obsidian-it.alf        # Alfos.app
tccutil reset AppleEvents be.obsidian-it.alf.mcp    # alfos-mcp shim
```

Calendar and Reminders (EventKit) grants use other service names:

```sh
tccutil reset Calendar be.obsidian-it.alf.cli
tccutil reset Reminders be.obsidian-it.alf.cli
```

## Error -1743 (AppleEvent not authorised)

**Symptom.** A tool or automation fails with an error ending in `(-1743)`, or the
permissions list shows an Automation row as denied.

**Cause.** `-1743` is `errAEEventNotPermitted`: macOS refused an Apple Event from
the responsible process to the target app, because you denied the prompt
earlier, or because the process had no usage description and macOS denied it
silently. Alfos embeds one in each binary, so the usual cause is a past "Don't
Allow". The identity to fix is the one that ran the call: `alfos` (CLI) for
launchd automations and `alfos run`, `alfos-mcp` for tools called by an MCP
client, `Alfos.app` for actions started from the cockpit. If the MCP shim is
launched from another app, that host app can be the responsible process
instead.

**Fix.** Turn the target on for that identity in System Settings > Privacy &
Security > Automation. If the entry is missing, reset it (previous section),
then retry the action; the prompt appears again.

```sh
tccutil reset AppleEvents be.obsidian-it.alf.cli
alfos bootstrap-permissions
```

## Reading Messages needs Full Disk Access

**Symptom.** `imessage.read` fails with "chat.db not readable (grant Full Disk
Access)".

**Cause.** Inbound messages come from `~/Library/Messages/chat.db`, which macOS
protects separately from Automation. Sending a message does not need it, reading
does. The database is opened read-only.

**Fix.** Open System Settings > Privacy & Security > Full Disk Access, click +,
and add the binary that runs the tool: `Alfos.app` for the cockpit, and the
embedded CLI for launchd automations. Add the shim too if an MCP client calls
`imessage.read`. The helpers are inside the app bundle.

```sh
open /Applications/Alfos.app/Contents/Helpers
```

Restart the process after granting. Note that Full Disk Access also lets that
binary read data that Alfos itself otherwise keeps behind TCC, so grant it only
if you use Messages reading (see the threat model, `docs/threat-model.md`).

## "Move Alfos to /Applications first"

**Symptom.** Alfos refuses to write MCP client configs or launchd agents and
asks you to move the app to /Applications first. The app path contains a random
`AppTranslocation` directory.

**Cause.** An app downloaded with a quarantine flag and launched from Downloads
or straight from a DMG is run by Gatekeeper from a randomised read-only copy
(App Translocation). The path changes at every launch, so any config or launch
agent pointing at it would break. Alfos 0.4.0 refuses to write them from there.

**Fix.** Quit Alfos, drag it into /Applications, eject the DMG, and open it from
/Applications. Then redo the step that was refused.

```sh
ls -d /Applications/Alfos.app
xattr -l /Applications/Alfos.app | grep -c quarantine
```

## tmux is missing

**Symptom.** An automation's log says `tmux session failed - falling back to
direct headless`, or "Open live run" in the cockpit opens a window that ends
immediately.

**Cause.** Background (headless) automation runs are hosted in a detached tmux
session so you can attach to the live agent. Alfos looks for tmux in
`/opt/homebrew/bin`, `/usr/local/bin` and `/usr/bin` only. Without tmux the run
still happens, but as a plain headless process with no live view.

**Fix.** Install it and the next run uses it.

```sh
brew install tmux
ls /opt/homebrew/bin/tmux /usr/local/bin/tmux 2>/dev/null
```

Run logs are in `~/alfos/.runtime/logs/<automation>.log`.

## scripts/test.sh versus swift test

**Symptom.** Bare `swift test` fails at link time with `library 'Testing' not
found`, even though the suites are plain XCTest.

**Cause.** On this toolchain, SwiftPM's generated test runner references the
Swift Testing entry point, but `swift test` does not add the platform
`Developer/Library/Frameworks` directory (where `Testing.framework` lives) to
the compiler and linker search paths. `xcodebuild` does.

**Fix.** Use the wrapper. It adds that path with `-F` for both the compiler and
the linker, then runs `swift test` and forwards its arguments.

```sh
scripts/test.sh
scripts/test.sh --filter SomeTests
```

## Sparkle says "no update found"

**Symptom.** You installed a newer build but Check for Updates reports you are up
to date, or the button is greyed out.

**Cause.** Sparkle compares the build number, `CFBundleVersion`, not the marketing
version. Release builds use `1000 + number of commits`, so the number only grows.
An installed build whose number is equal or higher than the feed's is never
offered an update, for example a local build made from a branch with more
commits than the release. Debug builds carry no `SUPublicEDKey` (the release
script injects it), so Sparkle fails to start and the updater is disabled by
design. The feed is the `appcast.xml` asset of the latest GitHub Release:
`https://github.com/alamparelli/alfos/releases/latest/download/appcast.xml`.

**Fix.** Compare the numbers, then install a release build.

```sh
defaults read /Applications/Alfos.app/Contents/Info CFBundleVersion
plutil -extract SUPublicEDKey raw /Applications/Alfos.app/Contents/Info.plist
log show --last 10m --predicate 'subsystem == "be.obsidian-it.alf" AND category == "Updater"'
```

An empty `SUPublicEDKey` result means a development build: download a release.

## Removing Alfos

**Symptom.** You want Alfos gone, including its background jobs.

**Cause.** Alfos leaves things outside the app bundle: launchd agents for
automations, entries in MCP client configs, the `alfos` command line symlink
(`~/.local/bin/alfos`, created by "Install command line tool" in Settings >
General), and the data directory `~/alfos`.

**Fix.** Run the uninstaller before deleting the app.

```sh
alfos uninstall            # asks for confirmation, keeps ~/alfos
alfos uninstall --yes      # same, without the prompt
alfos uninstall --purge    # also removes ~/alfos (audit log, rules, automations)
```

Without `--purge`, your data, audit log and automation folders stay, so a later
reinstall picks them up. Then drag `Alfos.app` to the Trash. Neither option
touches macOS privacy grants: they stay until you reset them.

```sh
for id in be.obsidian-it.alf be.obsidian-it.alf.cli be.obsidian-it.alf.mcp; do
  tccutil reset All "$id"
done
```
