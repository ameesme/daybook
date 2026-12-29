#!/usr/bin/env python3
import argparse
import collections
import datetime
import hashlib
import itertools
import json
import os
import re
import sys
import unicodedata

SOURCES = [
    "~/Library/Containers/co.noteplan.NotePlan-setapp/Data/Library/Application Support/co.noteplan.NotePlan-setapp",
    "~/Library/Containers/co.noteplan.NotePlan3/Data/Library/Application Support/co.noteplan.NotePlan3",
    "~/Library/Mobile Documents/iCloud~co~noteplan~NotePlan/Documents",
]
TEXT = (".md", ".txt", ".markdown")
MANIFEST = ".noteplan-import.json"
MAX_SIZE = 16 << 20
BAD = re.compile(r'[\\:*?"<>|#%\x00-\x1f\x7f]')
DAY = re.compile(r"^(\d{4})(\d\d)(\d\d)$")
PERIODS = [
    (re.compile(r"^\d{4}-W\d\d$"), "weeks"),
    (re.compile(r"^\d{4}-\d\d$"), "months"),
    (re.compile(r"^\d{4}-Q[1-4]$"), "quarters"),
    (re.compile(r"^\d{4}$"), "years"),
]
FENCE = re.compile(r"^\s*(```|~~~)")
RULE = re.compile(r"^\s*(\*\s*){3,}$")
OPEN_TASK = re.compile(r"^(\s*)([*+]) (?!\[[ xX<>-]\](\s|$))(?=\S)")
YAML = re.compile(r"^(\s*$|\s*#| +\S|-\s|[\w.-]+\s*:)")
CARD = "days as a card next to the day's own note"
COPIED = ["days", CARD, "weeks", "months", "quarters", "years", "other calendar notes", "notes", "attachments", "updated from noteplan"]
BEFORE = ["already imported", "already there", "moved in noteplan, kept at its place in daybook"]


def sha(data):
    return hashlib.sha256(data).hexdigest()


def blank(data):
    return not data.strip()


def fold(rel):
    return unicodedata.normalize("NFC", rel).casefold()


def clean_name(name, keep_ext=""):
    s = unicodedata.normalize("NFC", name)
    s = re.sub(r"\s+", " ", BAD.sub(" ", s)).strip()
    s = s.lstrip(". ").rstrip(" .~")
    room = 200 - len(keep_ext.encode())
    while len(s.encode()) > room:
        s = s[:-1].rstrip(" .~")
    return s or "untitled"


def front_matter(lines):
    if not lines or lines[0].strip() != "---":
        return 0
    for i, line in enumerate(lines[1:], 1):
        if line.strip() == "---":
            return i + 1
        if not YAML.match(line):
            return 0
    return 0


# NotePlan reads "* text" and "+ text" as an open task; daybook wants the box written out.
def tasks(text):
    out, code, changed = [], False, 0
    lines = text.split("\n")
    skip = front_matter(lines)
    for i, line in enumerate(lines):
        if i < skip:
            out.append(line)
            continue
        if FENCE.match(line):
            code = not code
        elif not code and not RULE.match(line):
            line, n = OPEN_TASK.subn(r"\1\2 [ ] ", line)
            changed += n
        out.append(line)
    return "\n".join(out), changed


def day_of(stem):
    m = DAY.match(stem)
    if not m:
        return None
    try:
        return datetime.date(int(m.group(1)), int(m.group(2)), int(m.group(3)))
    except ValueError:
        return None


def calendar_home(stem):
    day = day_of(stem)
    if day:
        return f"daily/{day.year:04d}/{day.isoformat()}", "days"
    period = next((folder for rx, folder in PERIODS if rx.match(stem)), None)
    return (f"book/{period}", period) if period else ("book/calendar", "other calendar notes")


def inside(a, b):
    if not os.path.exists(b):
        return False
    probe = a
    while not os.path.exists(probe):
        probe = os.path.dirname(probe)
    while True:
        if os.path.samefile(probe, b):
            return True
        parent = os.path.dirname(probe)
        if parent == probe:
            return False
        probe = parent


class Importer:
    def __init__(self, src, dest, args):
        self.src, self.dest, self.args = src, dest, args
        self.manifest = {}
        path = os.path.join(dest, MANIFEST)
        if os.path.exists(path):
            try:
                with open(path, encoding="utf-8") as f:
                    self.manifest = json.load(f)
            except (OSError, ValueError):
                sys.exit(f"{path} is damaged. move it away to import without it; notes changed in daybook since the last import then come back as copies")
        self.loaded = json.dumps(self.manifest, sort_keys=True)
        self.known = len(self.manifest) > 0
        self.taken = set()
        for base, dirs, files in os.walk(dest):
            dirs[:] = [d for d in dirs if not d.startswith(".")]
            for name in files:
                if not name.startswith("."):
                    self.taken.add(fold(os.path.relpath(os.path.join(base, name), dest).replace(os.sep, "/")))
        self.existing = len(self.taken)
        self.claimed = {fold(entry["to"]) for entry in self.manifest.values()}
        self.by_hash = collections.defaultdict(list)
        for key, entry in self.manifest.items():
            self.by_hash[entry["src"]].append(key)
        self.written = {}
        self.visited = set()
        self.count = {}
        self.notes = []
        self.renamed = []

    def tally(self, key, n=1):
        self.count[key] = self.count.get(key, 0) + n

    def note(self, line):
        self.notes.append(line)

    def read_dest(self, rel):
        try:
            with open(os.path.join(self.dest, rel), "rb") as f:
                return f.read()
        except OSError:
            return None

    # What sits at a place right now: nothing, what this run put there, or what is on disk.
    def at(self, rel):
        key = fold(rel)
        if key in self.written:
            return self.written[key], False
        if key not in self.taken and not os.path.lexists(os.path.join(self.dest, rel)):
            return None, False
        data = self.read_dest(rel)
        if data is None:
            return "unreadable", False
        return sha(data), blank(data)

    def record(self, key, rel, src_hash, out):
        self.manifest[key] = {"to": rel, "src": src_hash, "out": sha(out)}
        self.claimed.add(fold(rel))

    def write(self, rel, data, mtime):
        self.taken.add(fold(rel))
        self.written[fold(rel)] = sha(data)
        if self.args.dry_run:
            return
        path = os.path.join(self.dest, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        tmp = os.path.join(os.path.dirname(path), ".noteplan-import.tmp")
        with open(tmp, "wb") as f:
            f.write(data)
        os.utime(tmp, (mtime, mtime))
        os.replace(tmp, path)

    def numbered(self, rel):
        stem, ext = os.path.splitext(rel)
        yield rel
        for n in itertools.count(2):
            yield f"{stem} {n}{ext}"

    def again(self, key, seen, src_hash, out, mtime, rewritten):
        there, _ = self.at(seen["to"])
        if seen["src"] == src_hash and seen["out"] == sha(out):
            return self.tally("imported before, removed in daybook since" if there is None else "already imported")
        if there is None:
            self.tally("changed in noteplan, removed in daybook")
            return self.note(f"changed in NotePlan since the import, but removed in daybook, left alone: {key}")
        if there == sha(out):
            self.record(key, seen["to"], src_hash, out)
            return self.tally("already there")
        if there != seen["out"]:
            if seen["src"] == src_hash:
                self.tally("imported with other options before, edited in daybook since")
                return self.note(f"edited in daybook since the import, left alone: {key} -> {seen['to']}")
            self.tally("changed on both sides")
            return self.note(f"changed in NotePlan and in daybook since the import, left alone: {key} -> {seen['to']}")
        self.write(seen["to"], out, mtime)
        self.record(key, seen["to"], src_hash, out)
        self.tally("updated from noteplan")
        self.tally("open tasks rewritten", rewritten)

    # A note that only moved in NotePlan keeps its copy in daybook; the record follows it to its new name.
    def moved(self, key, src_hash):
        for old in self.by_hash.get(src_hash, []):
            entry = self.manifest.get(old)
            if entry and old not in self.visited and not os.path.exists(os.path.join(self.src, old)):
                del self.manifest[old]
                self.manifest[key] = entry
                self.tally("moved in noteplan, kept at its place in daybook")
                return True
        return False

    def place(self, key, wanted, data, mtime, kind, fallback=None):
        self.visited.add(key)
        src_hash = sha(data)
        out, rewritten = data, 0
        if kind != "attachments":
            try:
                text = data.decode("utf-8").lstrip("\ufeff").replace("\r\n", "\n")
                if not self.args.keep_tasks:
                    text, rewritten = tasks(text)
                out = text.encode("utf-8")
            except UnicodeDecodeError:
                self.tally("not valid UTF-8, copied as they are")
                self.note(f"not valid UTF-8, copied unchanged, daybook will not show it as text: {key}")
        if len(out) > MAX_SIZE:
            self.tally("too large")
            return self.note(f"too large for daybook, left out: {key}")
        if key in self.manifest:
            return self.again(key, self.manifest[key], src_hash, out, mtime, rewritten)
        if self.moved(key, src_hash):
            return
        there, empty = self.at(wanted)
        target = wanted
        if there is not None and not empty:
            spots = itertools.chain([wanted], self.numbered(fallback)) if fallback else self.numbered(wanted)
            for spot in spots:
                found, _ = self.at(spot)
                if found is None:
                    target = spot
                    break
                if found == sha(out) and fold(spot) not in self.claimed:
                    self.record(key, spot, src_hash, out)
                    return self.tally("already there")
            if fallback:
                kind = CARD
            else:
                self.renamed.append(f"{key} -> {target}")
        self.write(target, out, mtime)
        self.record(key, target, src_hash, out)
        self.tally(kind)
        self.tally("open tasks rewritten", rewritten)

    def load(self, path, key):
        try:
            with open(path, "rb") as f:
                return f.read(), os.path.getmtime(path)
        except OSError as err:
            self.tally("could not be read")
            self.note(f"could not be read ({err.strerror}): {key}")
            return None, 0

    def unlisted(self, err):
        self.tally("folders that could not be listed")
        self.note(f"could not list: {err.filename}")

    def attachments(self, folder, key, target):
        for base, dirs, files in os.walk(folder, onerror=self.unlisted):
            dirs.sort()
            for name in sorted(files):
                if name.startswith("."):
                    continue
                path = os.path.join(base, name)
                rel = os.path.relpath(path, folder).replace(os.sep, "/")
                if not self.args.attachments:
                    self.tally("attachments left behind (--attachments takes them)")
                    continue
                data, mtime = self.load(path, f"{key}/{rel}")
                if data is None:
                    continue
                parts = [clean_name(p) for p in rel.split("/")]
                self.place(f"{key}/{rel}", f"{target}/{'/'.join(parts)}", data, mtime, "attachments")

    def calendar(self):
        root = os.path.join(self.src, "Calendar")
        if not os.path.isdir(root):
            return
        names = [n for n in os.listdir(root) if not n.startswith(".")]
        common = collections.Counter(os.path.splitext(n)[1].lower() for n in names)
        for name in sorted(names, key=lambda n: (os.path.splitext(n)[0], -common[os.path.splitext(n)[1].lower()], n)):
            path = os.path.join(root, name)
            stem, ext = os.path.splitext(name)
            key = "Calendar/" + name
            if os.path.isdir(path):
                if name.endswith("_attachments"):
                    home, _ = calendar_home(name[: -len("_attachments")])
                    self.attachments(path, key, f"{home}/{clean_name(name)}")
                else:
                    self.tally("folders inside Calendar, not looked into")
                continue
            if ext.lower() not in TEXT:
                self.tally(f"not Markdown ({ext.lower() or 'no extension'})")
                continue
            data, mtime = self.load(path, key)
            if data is None:
                continue
            if blank(data):
                self.tally("empty")
                continue
            home, kind = calendar_home(stem)
            if kind == "days":
                self.place(key, f"{home}/note.md", data, mtime, kind, fallback=f"{home}/noteplan.md")
            else:
                self.place(key, f"{home}/{clean_name(stem, '.md')}.md", data, mtime, kind)

    def notes_folder(self):
        root = os.path.join(self.src, "Notes")
        if not os.path.isdir(root):
            return
        for base, dirs, files in os.walk(root, onerror=self.unlisted):
            for d in dirs:
                if os.path.islink(os.path.join(base, d)):
                    self.tally("linked folders, not followed")
            dirs.sort()
            rel_dir = os.path.relpath(base, root).replace(os.sep, "/")
            parts = [] if rel_dir == "." else rel_dir.split("/")
            if parts and parts[0] == "@Trash" and not self.args.trash:
                self.tally("in @Trash (--trash takes them)", sum(os.path.splitext(f)[1].lower() in TEXT for _, _, fs in os.walk(base) for f in fs))
                dirs[:] = []
                continue
            attached = any(p.endswith("_attachments") for p in parts)
            target_dir = "/".join(["book"] + [clean_name(p) for p in parts])
            for name in sorted(files):
                stem, ext = os.path.splitext(name)
                if name.startswith("."):
                    if ext.lower() in TEXT:
                        self.tally("hidden notes (name starts with a dot)")
                    continue
                path = os.path.join(base, name)
                key = "/".join(["Notes"] + parts + [name])
                if attached:
                    if not self.args.attachments:
                        self.tally("attachments left behind (--attachments takes them)")
                        continue
                    data, mtime = self.load(path, key)
                    if data is not None:
                        self.place(key, f"{target_dir}/{clean_name(name)}", data, mtime, "attachments")
                    continue
                if ext.lower() not in TEXT:
                    self.tally(f"not Markdown ({ext.lower() or 'no extension'})")
                    continue
                data, mtime = self.load(path, key)
                if data is None:
                    continue
                if blank(data):
                    self.tally("empty")
                    continue
                self.place(key, f"{target_dir}/{clean_name(stem, '.md')}.md", data, mtime, "notes")

    def gone(self):
        for key, entry in sorted(self.manifest.items()):
            if key not in self.visited and not os.path.exists(os.path.join(self.src, key)):
                self.tally("gone from noteplan, still in daybook")
                self.note(f"moved, renamed or deleted in NotePlan, its copy is still in daybook: {entry['to']}")

    def save(self):
        if self.args.dry_run or json.dumps(self.manifest, sort_keys=True) == self.loaded:
            return
        os.makedirs(self.dest, exist_ok=True)
        tmp = os.path.join(self.dest, MANIFEST + ".tmp")
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(self.manifest, f, ensure_ascii=False, indent=0, sort_keys=True)
        os.replace(tmp, os.path.join(self.dest, MANIFEST))

    def run(self):
        try:
            self.calendar()
            self.notes_folder()
            self.gone()
        finally:
            self.save()


def main():
    p = argparse.ArgumentParser(description="Copy NotePlan notes into a daybook notes folder. The NotePlan folder is only read, never changed.")
    p.add_argument("dest", help="the daybook notes folder: the Mac app's folder, a folder kept in sync by `daybook sync`, or the server's own")
    p.add_argument("--from", dest="src", help="the NotePlan folder that holds Calendar and Notes; found by itself when left out")
    p.add_argument("-n", "--dry-run", action="store_true", help="say what would happen and write nothing")
    p.add_argument("--trash", action="store_true", help="also take notes from @Trash")
    p.add_argument("--attachments", action="store_true", help="also take the files in *_attachments folders")
    p.add_argument("--keep-tasks", action="store_true", help='leave "* task" as it is instead of rewriting it to "* [ ] task"')
    p.add_argument("--no-record", action="store_true", help="go on although this folder holds notes and no record of an earlier import")
    p.add_argument("-v", "--verbose", action="store_true", help="list every note that got another name")
    args = p.parse_args()

    src = args.src or next((os.path.expanduser(s) for s in SOURCES if os.path.isdir(os.path.expanduser(s))), None)
    if not src or not os.path.isdir(src):
        sys.exit("no NotePlan folder found; pass one with --from")
    src, dest = os.path.realpath(src), os.path.realpath(os.path.expanduser(args.dest))
    if not (os.path.isdir(os.path.join(src, "Calendar")) or os.path.isdir(os.path.join(src, "Notes"))):
        sys.exit(f"{src} has no Calendar or Notes folder, so it is not a NotePlan folder")
    if inside(dest, src) or inside(src, dest):
        sys.exit("the daybook folder and the NotePlan folder must not be inside each other")

    job = Importer(src, dest, args)
    if not job.known and job.existing > 20 and not args.no_record:
        sys.exit(f"{dest} holds {job.existing} notes and no record of an earlier import ({MANIFEST}).\n"
                 "if NotePlan was imported before, run this against the folder that has the record: without it, notes you changed or deleted in daybook come back as copies.\n"
                 "to import here anyway, add --no-record")
    job.run()

    print(f"from {src}")
    print(f"to   {dest}" + ("   (dry run, nothing written)" if args.dry_run else ""))
    for key in COPIED:
        if job.count.get(key):
            print(f"{job.count[key]:7d}  {key}")
    if job.count.get("open tasks rewritten"):
        print(f"{job.count['open tasks rewritten']:7d}  open tasks rewritten as boxes")
    if job.renamed:
        print(f"{len(job.renamed):7d}  got another name because the first was taken" + ("" if args.verbose else " (-v lists them)"))
        if args.verbose:
            for line in job.renamed:
                print("         " + line)
    if any(job.count.get(k) for k in BEFORE):
        print("in daybook from an earlier run:")
        for key in BEFORE:
            if job.count.get(key):
                print(f"{job.count[key]:7d}  {key}")
    rest = [k for k in job.count if k not in COPIED + BEFORE and k != "open tasks rewritten"]
    if rest:
        print("left out or left alone:")
        for key in sorted(rest):
            print(f"{job.count[key]:7d}  {key}")
    for line in job.notes:
        print("note: " + line)
    if not args.dry_run and job.manifest:
        print(f"the record of this import is {os.path.join(dest, MANIFEST)}; later runs need it, so keep importing into this folder")


if __name__ == "__main__":
    main()
