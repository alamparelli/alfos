# AppleScript Dictionaries - Alfos reference

> Scanned from the machine, generated from sdef on macOS 15 (`sdef` + Info.plist).
> An app is "scriptable" if its `Info.plist` declares `NSAppleScriptEnabled=YES`
> and/or `OSAScriptingDefinition` (which points to a `.sdef`), or if it ships a `.sdef`
> in `Contents/Resources/`. A dictionary is read with `sdef /path/App.app`.

The Alfos harness (`OSAScript.run`) drives these apps through these dictionaries. See
the "Used by Alfos" columns for the mapping to the current tools.

---

## 1. Inventory of scriptable apps (this machine)

### Apple apps - relevant for a PIM/mail agent

| App | Bundle ID | Dictionary | Used by Alfos |
|-----|-----------|------------|---------------|
| **Mail** | `com.apple.mail` | Mail.sdef | yes: mail.* (headers/audit/search/body/draft/send/reply/forward/delete/move/archive/flag) |
| **Reminders** | `com.apple.reminders` | Reminders.sdef | yes: reminder.lists/find/add |
| **Calendar** | `com.apple.iCal` | iCal.sdef | yes: cal.add (write), reads go through EventKit |
| **Notes** | `com.apple.Notes` | Notes.sdef | yes: note.add |
| **Contacts** | `com.apple.AddressBook` | Contacts.sdef | no: opportunity (resolve sender to contact) |
| **Messages** | `com.apple.MobileSMS` | Messages.sdef | no: (WhatsApp via URL scheme instead) |
| **System Events** | `com.apple.systemevents` | (CoreServices) | yes: keystroke (WhatsApp autosend) + UI scripting |
| **Finder** | `com.apple.finder` | (CoreServices) | no |

### Apple apps - others (scriptable, not relevant for Alfos)

| App | Bundle ID | Source |
|-----|-----------|--------|
| Music | `com.apple.Music` | sdef |
| TV | `com.apple.TV` | sdef |
| Photos | `com.apple.Photos` | sdef |
| Shortcuts | `com.apple.shortcuts` | sdef |
| Automator | `com.apple.Automator` | NSAppleScriptEnabled |
| Preview | `com.apple.Preview` | NSAppleScriptEnabled |
| QuickTime Player | `com.apple.QuickTimePlayerX` | sdef |
| TextEdit | `com.apple.TextEdit` | NSAppleScriptEnabled |
| System Settings | `com.apple.systempreferences` | sdef |
| Script Editor | `com.apple.ScriptEditor2` | NSAppleScriptEnabled |
| System Information | `com.apple.SystemProfiler` | NSAppleScriptEnabled |
| Terminal | `com.apple.Terminal` | sdef |
| Console | `com.apple.Console` | sdef |
| Screen Sharing | `com.apple.ScreenSharing` | sdef |
| Bluetooth File Exchange | `com.apple.BluetoothFileExchange` | sdef |

### Scriptable third-party apps

| App | Bundle ID | Source |
|-----|-----------|--------|
| Safari | `com.apple.Safari` | sdef |
| Google Chrome | `com.google.Chrome` | sdef (scripting.sdef) |
| Vivaldi | `com.vivaldi.Vivaldi` | sdef |
| Firefox | `org.mozilla.firefox` | NSAppleScriptEnabled |
| iTerm | `com.googlecode.iterm2` | sdef |
| Spotify | `com.spotify.client` | sdef |
| VLC | `org.videolan.vlc` | NSAppleScriptEnabled |
| iMovie | `com.apple.iMovieApp` | NSAppleScriptEnabled |
| Keynote | `com.apple.iWork.Keynote` | sdef |
| Numbers | `com.apple.iWork.Numbers` | sdef |
| Pages | `com.apple.iWork.Pages` | sdef |
| Xcode | `com.apple.dt.Xcode` | sdef |

> Many apps (Obsidian, VS Code, WhatsApp, Docker, Electron browsers, etc.)
> are **not** scriptable (no `.sdef`, no `NSAppleScriptEnabled`).
> For those: URL schemes, `System Events` (UI scripting), or nothing.

---

## 2. Mail - `com.apple.mail`

### Commands
`delete`, `duplicate`, `move`, `bounce`, `check for new mail`, `extract name from`,
`extract address from`, `forward`, `GetURL`, `import Mail mailbox`, `mailto`,
`perform mail action with messages`, `redirect`, `reply`, `send`, `synchronize`

### Classes
rich text, attachment, paragraph, word, character, attribute run, **outgoing message**,
ldap server, message viewer, signature, **message**, **account**, imap account,
iCloud account, pop account, smtp server, **mailbox**, **rule**, rule condition,
recipient, bcc/cc/to recipient, container, header, **mail attachment**

### `message` (properties)
| Property | Type | Access | Alfos |
|----------|------|--------|-------|
| id | integer | r | |
| all headers | text | r | |
| mailbox | mailbox | rw | yes: move/archive |
| content | rich text | r | yes: mail.body |
| date received | date | r | yes: criteria/display |
| date sent | date | r | yes: reply attribution |
| deleted status | boolean | rw | opportunity (in-place expunge) |
| **flagged status** | boolean | rw | yes: mail.flag |
| **flag index** | integer | rw | yes: mail.flag (color 0-6) |
| junk mail status | boolean | rw | opportunity (mark as spam) |
| read status | boolean | rw | (read-only on the Alfos side, \Seen is not written) |
| message id | text | r | yes: IMAP archive (Message-ID) |
| source | text | r | |
| reply to | text | r | |
| message size | integer | r | yes: criteria/audit |
| sender | text | r | yes: criteria |
| subject | text | r | yes: criteria |
| was forwarded / redirected / replied to | boolean | r | |

### `mailbox` (properties)
| Property | Type | Access |
|----------|------|--------|
| name | text | rw |
| unread count | integer | r |
| account | account | r |
| container | mailbox | r |

### `account` (key properties)
`name`, `id` (r), `password` (rw - *not used: Alfos goes through the Keychain*),
`account type` (r), `email addresses`, `full name`, `enabled`, `user name`,
`port`, `server name`, `uses ssl`, **`move deleted messages to trash`** (rw - the
`smdm` property, key to the archive gotcha with IMAP providers that treat delete as
archive), `include when getting new mail`.

### Unwired opportunities
- `junk mail status`: a `mail.junk` tool (mark/unmark spam).
- `perform mail action with messages` + `rule`/`rule condition` classes: Mail rules.
- `redirect` / `bounce` (unlike forward, they keep the original sender).
- `import Mail mailbox`, `synchronize`.

---

## 3. Reminders - `com.apple.reminders`

**Commands**: `show`
**Classes**: account, **list**, **reminder**

### `reminder`
| Property | Type | Access | Alfos |
|----------|------|--------|-------|
| name | text | rw | yes: reminder.add |
| id | text | r | |
| container | list | r | |
| creation date / modification date | date | r | |
| body | text | rw | yes: reminder.add (notes) |
| completed | boolean | rw | opportunity (check off a reminder) |
| completion date | date | rw | |
| due date | date | rw | yes: reminder.add (due) |
| allday due date | date | rw | opportunity |
| remind me date | date | rw | opportunity |
| priority | integer | rw | opportunity |
| flagged | boolean | rw | |

### `list`
`id` (r), `name` (rw), `color` (rw), `emblem` (rw) - read by `reminder.lists`.

> Warning: Reminders through AppleScript is slow (it walks the lists). Possible upgrade:
> EventKit (`EKReminder`, like `CalendarService`), which requires
> `NSRemindersFullAccessUsageDescription`.

---

## 4. Calendar - `com.apple.iCal`

**Commands**: `create calendar`, `reload calendars`, `switch view`, `view calendar`, `GetURL`, `show`, `make`, `save`
**Classes**: **calendar**, display/mail/sound/open file alarm, attendee, **event**

### `event`
`summary`, `description`, `start date`, `end date`, `allday event`, `recurrence`,
`status`, `location`, `uid` (r), `url`, `stamp date`, `excluded dates`.

### `calendar`
`name`, `title`, `color`, `calendarIdentifier` (r), `writable` (r), `description`.

> Alfos: **writes** go through AppleScript (`cal.add`), **reads** go through EventKit
> (`CalendarService`) because AppleScript does not read iCloud calendars
> reliably. `cal.update` also uses EventKit.
>
> Tip (future): if an event is created **from a mail**, link the mail to the
> event: `url` = `message://%3C<Message-ID>%3E` (reopens the mail) or
> sender/subject in `description`. A calendar agent should do this
> automatically, without being asked again. (`cal.add` does not have a url/notes field yet.)

---

## 5. Notes - `com.apple.Notes`

**Commands**: `open note location`, `show`
**Classes**: account, **folder**, **note**, attachment

### `note`
`name` (rw), `id` (r), `container` (folder, r), `body` (text rw, HTML),
`plaintext` (r), `creation date` / `modification date` (r), `password protected` (r), `shared` (r).

> Alfos: `note.add` (name + HTML body). Opportunity: reading (`note.find`).

---

## 6. Contacts - `com.apple.AddressBook`

**Commands**: `make`, `add`, `remove`, `save`, `perform action`, etc.
**Classes**: **person**, **group**, address, email, phone, url, social profile, instant message, etc.

### `person` (excerpt)
`name` (r), `first name`, `last name`, `nickname`, `organization`, `company`,
`job title`, `department`, `note`, `birth date`, `image`, `vcard` (r), `home page`.
Elements: `email`, `phone`, `address`, `url`, `social profile`.

> Not used yet. Strong opportunity: resolve `sender` to a contact name
> for classification (personal vs automated).

---

## 7. Messages - `com.apple.MobileSMS`

**Commands**: `send`, `login`, `logout`
**Classes**: participant, account, **chat**, file transfer

`chat`: `id` (r), `name` (r), `account` (r).

> Not used. Alfos sends WhatsApp via URL scheme + `System Events` keystroke. `Messages`
> has a native `send` (iMessage/SMS), an opportunity if an auditable SMS channel is needed.

---

## 8. System Events - `com.apple.systemevents`

The Swiss Army knife of scripting: **UI scripting** (drive any non-scriptable app)
plus file/system access.

**Key commands**: `keystroke`, `key code`, `key down/up`, `click`, `select`,
`perform`, `do folder action`, `log out`, `restart`, `shut down`, `sleep`,
`begin/end transaction`.
**UI classes**: `process`, `application process`, `window`, `button`, `menu`,
`menu item`, `text field`, `text area`, `checkbox`, `pop up button`, `table`,
`row`, `UI element`, etc. + `property list file` (read/write plists), `file`,
`folder`, `disk`.

> Alfos: used for `keystroke return` (WhatsApp autosend). Requires the
> **Accessibility** permission.

---

## 9. Finder - `com.apple.finder`

**Commands**: `open`, `move`, `delete`, `duplicate`, `copy`, `make`, `reveal`,
`eject`, `empty` (trash), `data size`, `select`, `sort`, `clean up`, etc.
**Classes**: `item`, `container`, `folder`, `file`, `disk`, `alias file`,
`Finder window`, `desktop window`, `trash-object`, `label`.

> Not used. Could be useful someday: file operations (exported attachments).

---

## 10. Media apps / browsers (summary)

- **Music** (`com.apple.Music`): `play`, `pause`, `next/previous track`, `search`,
  `add`, `download`, `convert`, etc. Classes `track`, `playlist`, `library playlist`.
- **Safari** (`com.apple.Safari`): `do JavaScript`, `add reading list item`,
  `search the web`, `email contents`, `show privacy report`. Class `tab`.
- **Google Chrome / Vivaldi** (Chromium): full `scripting.sdef` dictionary
  (tabs, windows, `execute javascript`). Firefox/VLC: `NSAppleScriptEnabled` but
  a minimal dictionary.

---

## Appendix - reading a dictionary

```bash
sdef /System/Applications/Mail.app                 # raw XML
sdef /System/Applications/Mail.app | open -f -a "Script Editor"   # readable rendering
osascript -e 'tell application "Mail" to get name of every mailbox of every account'
```
