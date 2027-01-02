<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/logo-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="assets/logo.svg">
  <img alt="daybook" src="assets/logo.svg" width="300">
</picture>

> Daily notes as plain Markdown files, synced to every device you have.

daybook gives every day a note. You write in it and tick things off in it, and
the next day starts clean. Agents that work for you write next to your note,
each in their own file, so a day also shows what they did. All of it is text
files in a folder on a machine you own. One small server keeps your devices in
sync and remembers every version.

![daybook on a Mac, an iPad and an iPhone](docs/devices.png)

## How it works

### Days
Every day is a folder with one `note.md`, made for you in the morning. The
calendar is how you get around: a dot marks a day you wrote on, a ring a day
with more cards.

To-dos are lines in the note, `- [ ] call mum`. There is no separate list:
what you did not do yesterday stays in yesterday.

### Cards
A day can hold more than its own note. Every other file in the day's folder is
a card under it. The plus adds one: it starts with a heading, and the heading
becomes the file name. Click in any card to write there.

Agents use the same thing to leave a trail. An agent on the same machine
appends to a file in the day's folder; one elsewhere pairs with the server and
can do exactly two things: read, and add lines to its own file of the day.

```sh
echo "- 09:12 summarised 14 mails" >> notes/daily/2026/2026-12-26/hermes.md
```

### Book
Notes that do not belong to a day live in `book/`, in folders. A new note
starts with a heading, and its first line becomes its file name. A `/` in that
line makes a folder.

### Files
```
notes/
  daily/2026/2026-12-26/note.md      your note for the day
  daily/2026/2026-12-26/hermes.md    another card of that day, here an agent's
  book/little camera/kickstarter.md  everything else
  .daybook/                          the log and old versions
```

The files are the truth. Edit them with any editor, `grep` them, back them up,
put them in git. The server notices within two seconds and syncs the change.

### Sync
A device sends what you typed, together with the version it was typed on top
of. If the note changed elsewhere in the meantime, the server merges the two
line by line. Where both changed the same line, both versions stay, so nothing
you wrote is ever dropped and no note gets conflict markers.

Every version is kept, and the editor uses them: undo does not run out. It
goes back through what you typed, and then through every saved version of the
note, across devices and restarts.

Without a server, the Mac, iPhone and iPad apps sync through iCloud instead.

### Writing
Markdown is drawn as you type: headings are headings, boxes are boxes. The
Markdown characters only show on the line your cursor is on. On a phone a
strip of formatting buttons sits on top of the keyboard.

| | |
|---|---|
| <kbd>⌘K</kbd> | find a day ("today", "fri", "24 dec"), a note, or any line in any note |
| <kbd>⌘\\</kbd> | put the side pane away, or bring it back |
| <kbd>⌘<</kbd> <kbd>⌘></kbd> | the day before, the day after |
| <kbd>⌘↵</kbd> | tick a box, or make the line a to-do |
| <kbd>⌘B</kbd> <kbd>⌘I</kbd> <kbd>⌘U</kbd> | bold, italic, underline |
| <kbd>⌘Z</kbd> | undo, without end |

Enter continues a list, Tab indents it. On Windows and Linux, <kbd>ctrl</kbd>.

## Other features
- **Signed log**: every change is a line in an append-only log that names who
  made it. Devices sign their requests with an Ed25519 key, and each line
  carries the hash of the one before. A changed or missing line in the middle
  shows, and so does a note that no longer matches its signature. Someone who
  owns the server can still rewrite the whole log.
- **Offline**: what you type is kept on the device and sent when the server is
  back.
- **Any text file**: JSON, YAML and friends open as they are.
- **Crash safe**: files are replaced in one step and the log follows the files,
  so a power cut costs nothing. `daybook verify` checks everything.
- **Home Assistant**: runs as an app with a sidebar panel, behind Home
  Assistant's own login.
- **One program**: 9 MB, with the web app inside. It needs no database.

## Installation

### Home Assistant

See [homeassistant/daybook](homeassistant/daybook/README.md).
The notes land in `/share/daybook`, where your other apps can reach them.

### Docker

```sh
TZ=Europe/Amsterdam docker compose up -d --build
docker compose logs       # shows the pairing code
```

The time zone decides when a new day starts.

### From source

Needs Go.

```sh
make
./daybook serve           # notes go in ./notes, web app on http://localhost:8750
```

The log prints a pairing code. Open the web app, enter it, and write.

## More devices

Each device pairs once, with a code from the devices button in the web app or
from `daybook code` on the server.

```sh
daybook pair http://server:8750 XXXX-XXXX my-macbook
daybook sync ~/notes      # keeps a folder in sync, both ways
```

The Mac and iPhone apps ask for the same code when they first open, and keep
the notes as plain files: in a folder you pick on the Mac, in Files on the
iPhone. The Mac app also opens any Markdown, JSON or text file from Finder.

An agent gets a code of its own, which pairs nothing but an agent:

```sh
daybook code --agent                    # on the server
daybook pair http://server:8750 XXXX-XXXX hermes --agent
daybook log "summarised 14 mails"       # adds "- 09:12 summarised 14 mails"
daybook cat daily/@today/note.md        # read what the human planned
```

Signing proves who sent a request; it does not hide the notes. Put TLS in
front (`--tls-cert`, `--tls-key`, or a proxy) when the network is not yours.

## Trust, but verify

```sh
daybook history daily/2026/2026-12-26/note.md   # every version: when, who, how
daybook verify                                  # log, versions and signatures all hold
```

## How it is made

| Folder | What |
|---|---|
| `server/` | the server and the `daybook` command, in Go |
| `clients/web/` | the web app, plain JavaScript without a build step |
| `clients/apple/` | the Mac, iPhone and iPad app, in Swift |
| `clients/cli/` | what `daybook sync` runs on |
| `homeassistant/` | the Home Assistant app |
| `design/` | the design file, made in OpenPencil |

[SPEC.md](docs/SPEC.md) describes the file format and the protocol, which is
all a new client needs to know.

| | |
|---|---|
| Program | 9 MB, one file |
| Memory, ten years of notes (11,000 files) | 28 MB |
| Start, ten years of notes | 0.2 s |
| Search through all of them | under 0.1 s |
| Idle | under 1% of one core |

`make test` tests the server and sync, including four machines making random
edits that must end up identical, with no line lost or doubled. The Swift tests
run with `swift test` in `clients/apple/`, after `make`.

## Status

Version 1.0. The web app has been tested in Chrome, on a desktop and at phone
size, and on an iPhone inside Home Assistant. Safari on a desktop and Firefox
have not been tried yet. Old versions are kept forever for now, there is no way
to thin them out.

## Privacy

daybook collects nothing. The apps come with the
[privacy policy](https://amaranthstudio.com/apps/privacy) and
[terms](https://amaranthstudio.com/apps/terms) of amaranth studio.

## License

[MIT](LICENSE). A project by [amaranth studio](https://amaranthstudio.com/).
