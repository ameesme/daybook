# daybook: file format and protocol

Everything a client needs to know. The Go code in `clients/cli/` is the reference.

## The vault

A vault is a folder. Its files are the notes; nothing about them is special.

| Path | What |
|---|---|
| `daily/YYYY/YYYY-MM-DD/note.md` | the note of a day; the server creates today's, empty |
| `daily/YYYY/YYYY-MM-DD/NAME.md` | what agent NAME wrote that day |
| `book/**` | notes that do not belong to a day |
| `.daybook/` | the server's own files, below |

Paths are relative, `/`-separated, UTF-8 in NFC. Not allowed: names starting
with `.` or ending in `~`, `.` or a space, the characters `\ : * ? " < > |`,
and two paths that differ only by case. Files and folders with such names are
left alone and not synced. Files over 16 MB are not synced either.

### `.daybook/`

| File | What |
|---|---|
| `vault` | random id of this vault |
| `log.jsonl` | every change, one JSON object per line, append-only |
| `objects/ab/cdef…` | every version of every file, named by its SHA-256 |
| `devices.json` | paired devices: name, kind, public key |
| `codes/` | unused pairing codes |
| `sync.json` | on a client: the version of each file last agreed with the server |

A log line:

```json
{"seq":6,"time":"2026-12-26T09:12:00.000Z","path":"daily/2026/2026-12-26/note.md",
 "hash":"5ad4…","size":59,"parent":"285d…","merge":"969c…","by":"my-macbook",
 "via":"merge","flag":"overlap","proof":"eyJ…","prev":"77a1…"}
```

`hash` is the content after the change, empty for a delete. `parent` is the
version it replaced. `by` is a device name, `fs` for an edit made on disk, or
`daybook`. `side` marks a version that was merged and never current. `proof`
is the device's signed request. `prev` is the SHA-256 of the previous line, so
a changed or missing line shows. Deleting `.daybook/` loses history and
pairings, never notes.

The files are the truth and the log follows: on a write the server stores the
version, replaces the file (write, fsync, rename), then appends the log line.
After a crash anywhere in between, the next scan logs what is on disk.

## Sync

State on a client: for each file, the hash it last agreed on with the server
(`base`), and the server's `seq` it has seen. Then:

1. `GET /api/v1/changes?since=SEQ&mark=MARK&wait=25` answers as soon as anything changed:
   `{"vault","seq","mark","reset","changes":[{"path","hash","size","seq","time","by"}]}`.
   `hash` empty means deleted. `since=0` lists every file. Keep
   `mark`, the hash of the log line at `seq`, and send it along next time.
   `reset` means the server is not where the client left it (a restored
   backup): forget all bases and start from `since=0`; never delete anything
   because of it. Check every path before writing: it comes off the network.
2. A file changed on the server and not locally: `GET /api/v1/object/HASH`,
   check that the content has that hash and that the file did not change in
   the meantime, write it, set base.
3. A file changed locally: `PUT /api/v1/file/PATH?base=BASE` with the content.
   Answer: `{"hash","seq","sent","merged","flag","content"}`. If `merged` is
   false, set base to `hash`. If true the server merged with what it had:
   replace the local text with `content` (or fetch `hash`) and set base to
   `hash`. If the text changed again while the request was out, set base to
   `sent` instead and send again; the server kept that version to merge on.
4. A file deleted locally: `DELETE /api/v1/file/PATH?base=BASE`. If the file
   changed on the server in the meantime the delete is ignored and the answer
   carries the current content: an edit beats a delete, both ways. Only a file
   that is certainly gone counts as deleted: not one that cannot be read, nor a
   folder that is not mounted.

Merging is by line, on the server, against the base version. Changes that do
not touch the same lines are both applied. Where they do, both versions are
kept, the server's first, shared lines once, flag `overlap`. Files that are
not text: the later write wins, the earlier one stays in history (`lww`).

## Other calls

| Call | What |
|---|---|
| `GET /api/v1/file/PATH` | content; header `X-Daybook-Hash` |
| `POST /api/v1/append/PATH[?stamp=1]` | add the body as a new last line; `stamp` prefixes `- HH:MM ` |
| `GET /api/v1/history/PATH` | log entries of a path, oldest first: what undo walks back through |
| `GET /api/v1/search?q=WORDS[&prefix=P]` | lines containing every word |
| `GET /api/v1/titles` | first line of every Markdown note outside `daily/`, by path |
| `GET /api/v1/info` | server version, vault id, today's date, who you are |
| `GET`, `POST /api/v1/devices`, `DELETE /api/v1/devices/NAME` | list, new pairing code, unpair |

In a path, `@today` stands for the server's current day folder (`2026/2026-12-26`)
and `@me` for the caller's name: `daily/@today/@me.md`.

## Pairing and signing

`POST /api/v1/pair` with `{"code","name","kind","key"}`. `kind` is `device`
(everything), `agent` (read everything, append to its own file of the day, give or take a day) or `web`.
`key` is an Ed25519 public key, base64url without padding. Codes work once and
for 15 minutes. Names are lowercase letters, digits and dashes, and are never
reused.

A paired device signs each request as a JWT (RFC 7519) with EdDSA (RFC 8037),
sent as `Authorization: Bearer JWT`:

```json
{"alg":"EdDSA","typ":"JWT"}
{"iss":"my-macbook","iat":1798275120,"exp":1798275180,"jti":"random",
 "htm":"PUT","htp":"/api/v1/file/book/a.md?base=285d…","bh":"sha256 of the body, hex"}
```

The server checks the signature against the device's key, that `iat` is within
five minutes, that method, path and body match, and for writes that `jti` was
not used before. `htp` is the decoded path from `/api/` on, plus the query as
sent.

Pairing without a key returns a random token instead, to send as
`Authorization: Bearer TOKEN`; a browser gets it as an HttpOnly cookie, because
a page on plain HTTP cannot hold a key. Cookie requests that change anything
must carry an `X-Daybook` header. Run behind Home Assistant ingress, the server
trusts Home Assistant's login. Use TLS (`--tls-cert`, `--tls-key`, or a proxy)
when the network between device and server is not yours: signing proves who
sent a request, it does not hide the notes.
