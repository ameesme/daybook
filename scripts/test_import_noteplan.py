import argparse
import hashlib
import importlib.util
import os
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("noteplan", os.path.join(os.path.dirname(__file__), "import-noteplan.py"))
noteplan = importlib.util.module_from_spec(spec)
spec.loader.exec_module(noteplan)


def options(**over):
    base = dict(dry_run=False, trash=False, attachments=False, keep_tasks=False, no_record=False, verbose=False)
    base.update(over)
    return argparse.Namespace(**base)


def put(root, rel, text):
    path = os.path.join(root, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(text.encode() if isinstance(text, str) else text)


def get(root, rel):
    with open(os.path.join(root, rel), encoding="utf-8") as f:
        return f.read()


def tree(root):
    out = {}
    for base, _, files in os.walk(root):
        for name in files:
            path = os.path.join(base, name)
            with open(path, "rb") as f:
                out[os.path.relpath(path, root)] = (hashlib.sha256(f.read()).hexdigest(), os.path.getmtime(path))
    return out


class Tasks(unittest.TestCase):
    def test_open_tasks_get_a_box(self):
        text = "* call mum\n\t* nested\n+ milk\n* [x] done\n* [-] dropped\n* [>] moved\n- bullet\n**bold** line\n*italic*\n* * *\n* \n* [link](http://a.b)"
        out, n = noteplan.tasks(text)
        self.assertEqual(out, "* [ ] call mum\n\t* [ ] nested\n+ [ ] milk\n* [x] done\n* [-] dropped\n* [>] moved\n- bullet\n**bold** line\n*italic*\n* * *\n* \n* [ ] [link](http://a.b)")
        self.assertEqual(n, 4)

    def test_tab_indented_lines_end_the_front_matter_guess(self):
        out, n = noteplan.tasks("---\n# monday\n\t* follow up\n---\n* top")
        self.assertEqual(out, "---\n# monday\n\t* [ ] follow up\n---\n* [ ] top")

    def test_code_and_front_matter_are_left_alone(self):
        text = "---\ntitle: x\ntags:\n  - a\n---\n* task\n```\n* not a task\n```\n* again"
        out, n = noteplan.tasks(text)
        self.assertEqual(out, "---\ntitle: x\ntags:\n  - a\n---\n* [ ] task\n```\n* not a task\n```\n* [ ] again")
        self.assertEqual(n, 2)

    def test_a_rule_on_the_first_line_is_not_front_matter(self):
        out, n = noteplan.tasks("---\n* task\nplain words here\n---\n* more")
        self.assertEqual(out, "---\n* [ ] task\nplain words here\n---\n* [ ] more")


class Names(unittest.TestCase):
    def test_names_daybook_cannot_hold(self):
        self.assertEqual(noteplan.clean_name('a#b%c: "d"?'), "a b c d")
        self.assertEqual(noteplan.clean_name("  .hidden. "), "hidden")
        self.assertEqual(noteplan.clean_name("cafe\u0301"), "caf\u00e9")
        self.assertEqual(noteplan.clean_name("###"), "untitled")
        self.assertLessEqual(len((noteplan.clean_name("x" * 400, ".md") + ".md").encode()), 255)
        self.assertEqual(noteplan.clean_name("@Archive"), "@Archive")
        self.assertEqual(noteplan.clean_name("#. leading"), "leading")


class Import(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.src = os.path.join(self.tmp.name, "noteplan")
        self.dest = os.path.join(self.tmp.name, "daybook")
        put(self.src, "Calendar/20261224.txt", "# thursday\n* buy a tree\n")
        put(self.src, "Calendar/20261225.txt", "  \n")
        put(self.src, "Calendar/20269999.txt", "not a day\n")
        put(self.src, "Calendar/2026-W52.txt", "week notes\n")
        put(self.src, "Calendar/20261224_attachments/tree.png", b"\x89PNG\x00")
        put(self.src, "Notes/Werk/plan#1.txt", "# plan\n- step\n")
        put(self.src, "Notes/Werk/plan 1.md", "another\n")
        put(self.src, "Notes/@Trash/old.txt", "old\n")
        put(self.src, "Notes/Archive/page.html", "<p>x</p>")
        put(self.src, "Notes/root.md", "root\n")

    def tearDown(self):
        self.tmp.cleanup()

    def run_import(self, **over):
        job = noteplan.Importer(self.src, self.dest, options(**over))
        job.run()
        return job

    def test_everything_lands_in_its_place_and_the_source_stays_as_it_was(self):
        before = tree(self.src)
        job = self.run_import()
        self.assertEqual(tree(self.src), before)
        self.assertEqual(get(self.dest, "daily/2026/2026-12-24/note.md"), "# thursday\n* [ ] buy a tree\n")
        self.assertEqual(get(self.dest, "book/weeks/2026-W52.md"), "week notes\n")
        self.assertEqual(get(self.dest, "book/calendar/20269999.md"), "not a day\n")
        self.assertEqual(get(self.dest, "book/root.md"), "root\n")
        self.assertEqual({get(self.dest, "book/Werk/plan 1.md"), get(self.dest, "book/Werk/plan 1 2.md")}, {"# plan\n- step\n", "another\n"})
        self.assertFalse(os.path.exists(os.path.join(self.dest, "daily/2026/2026-12-25")))
        self.assertFalse(os.path.exists(os.path.join(self.dest, "book/@Trash")))
        self.assertFalse(os.path.exists(os.path.join(self.dest, "book/Archive")))
        self.assertEqual(job.count["empty"], 1)
        self.assertEqual(job.count["in @Trash (--trash takes them)"], 1)
        self.assertEqual(os.path.getmtime(os.path.join(self.dest, "book/root.md")), os.path.getmtime(os.path.join(self.src, "Notes/root.md")))

    def test_a_dry_run_writes_nothing(self):
        job = self.run_import(dry_run=True)
        self.assertFalse(os.path.exists(self.dest))
        self.assertEqual(job.count["days"], 1)

    def test_a_second_run_copies_nothing_and_leaves_edits_alone(self):
        self.run_import()
        put(self.dest, "book/root.md", "edited in daybook\n")
        after = tree(self.dest)
        job = self.run_import()
        self.assertEqual(tree(self.dest), after)
        self.assertEqual(job.count["already imported"], 6)

    def test_a_day_that_already_has_a_note_gets_a_card(self):
        put(self.dest, "daily/2026/2026-12-24/note.md", "written in daybook\n")
        self.run_import()
        self.assertEqual(get(self.dest, "daily/2026/2026-12-24/note.md"), "written in daybook\n")
        self.assertEqual(get(self.dest, "daily/2026/2026-12-24/noteplan.md"), "# thursday\n* [ ] buy a tree\n")

    def test_an_empty_note_of_the_day_is_filled(self):
        put(self.dest, "daily/2026/2026-12-24/note.md", "")
        self.run_import()
        self.assertEqual(get(self.dest, "daily/2026/2026-12-24/note.md"), "# thursday\n* [ ] buy a tree\n")

    def test_a_change_in_noteplan_follows_unless_daybook_changed_too(self):
        self.run_import()
        put(self.src, "Notes/root.md", "root, more\n")
        put(self.src, "Calendar/20261224.txt", "# thursday\n* buy two trees\n")
        put(self.dest, "daily/2026/2026-12-24/note.md", "# thursday\n* [x] buy a tree\n")
        job = self.run_import()
        self.assertEqual(get(self.dest, "book/root.md"), "root, more\n")
        self.assertEqual(get(self.dest, "daily/2026/2026-12-24/note.md"), "# thursday\n* [x] buy a tree\n")
        self.assertEqual(job.count["changed on both sides"], 1)

    def test_options(self):
        self.run_import(trash=True, attachments=True, keep_tasks=True)
        self.assertEqual(get(self.dest, "book/@Trash/old.md"), "old\n")
        self.assertEqual(get(self.dest, "daily/2026/2026-12-24/note.md"), "# thursday\n* buy a tree\n")
        self.assertTrue(os.path.exists(os.path.join(self.dest, "daily/2026/2026-12-24/20261224_attachments/tree.png")))


    def test_names_the_disk_folds_together_do_not_overwrite_each_other(self):
        put(self.src, "Notes/STRASSE.md", "note one\n")
        put(self.src, "Notes/Stra\u00dfe.txt", "note two\n")
        put(self.dest, "book/MASSE.md", "written in daybook\n")
        put(self.src, "Notes/Ma\u00dfe.txt", "from noteplan\n")
        self.run_import()
        texts = {get(self.dest, os.path.join("book", n)) for n in os.listdir(os.path.join(self.dest, "book")) if n.endswith(".md")}
        self.assertTrue({"note one\n", "note two\n", "written in daybook\n", "from noteplan\n"} <= texts)

    def test_a_run_without_the_record_adds_nothing(self):
        put(self.src, "Calendar/20261224.md", "a twin for the same day\n")
        self.run_import()
        os.remove(os.path.join(self.dest, noteplan.MANIFEST))
        after = {k for k in tree(self.dest) if not k.startswith(".")}
        self.run_import()
        self.assertEqual({k for k in tree(self.dest) if not k.startswith(".")}, after)

    def test_a_note_moved_in_noteplan_is_not_copied_twice(self):
        self.run_import()
        os.makedirs(os.path.join(self.src, "Notes/@Archive"))
        os.rename(os.path.join(self.src, "Notes/root.md"), os.path.join(self.src, "Notes/@Archive/root.md"))
        job = self.run_import()
        self.assertFalse(os.path.exists(os.path.join(self.dest, "book/@Archive/root.md")))
        self.assertEqual(job.count["moved in noteplan, kept at its place in daybook"], 1)
        self.assertEqual(job.manifest["Notes/@Archive/root.md"]["to"], "book/root.md")

    def test_a_note_deleted_in_noteplan_is_reported_and_kept(self):
        self.run_import()
        os.remove(os.path.join(self.src, "Notes/root.md"))
        job = self.run_import()
        self.assertEqual(get(self.dest, "book/root.md"), "root\n")
        self.assertEqual(job.count["gone from noteplan, still in daybook"], 1)

    def test_other_options_on_a_second_run_reach_untouched_notes_only(self):
        self.run_import(keep_tasks=True)
        self.assertEqual(get(self.dest, "daily/2026/2026-12-24/note.md"), "# thursday\n* buy a tree\n")
        self.run_import()
        self.assertEqual(get(self.dest, "daily/2026/2026-12-24/note.md"), "# thursday\n* [ ] buy a tree\n")
        put(self.dest, "daily/2026/2026-12-24/note.md", "# thursday\n* [x] buy a tree\n")
        job = self.run_import(keep_tasks=True)
        self.assertEqual(get(self.dest, "daily/2026/2026-12-24/note.md"), "# thursday\n* [x] buy a tree\n")
        self.assertEqual(job.count["imported with other options before, edited in daybook since"], 1)

    def test_the_same_change_on_both_sides_is_not_a_conflict(self):
        self.run_import()
        put(self.src, "Calendar/20261224.txt", "# thursday\n* [x] buy a tree\n")
        put(self.dest, "daily/2026/2026-12-24/note.md", "# thursday\n* [x] buy a tree\n")
        job = self.run_import()
        self.assertNotIn("changed on both sides", job.count)
        put(self.src, "Calendar/20261224.txt", "# thursday\n* [x] buy a tree\n* wrap it\n")
        self.run_import()
        self.assertEqual(get(self.dest, "daily/2026/2026-12-24/note.md"), "# thursday\n* [x] buy a tree\n* [ ] wrap it\n")

    def test_a_note_removed_in_daybook_stays_removed_and_is_counted(self):
        self.run_import()
        os.remove(os.path.join(self.dest, "book/root.md"))
        job = self.run_import()
        self.assertFalse(os.path.exists(os.path.join(self.dest, "book/root.md")))
        self.assertEqual(job.count["imported before, removed in daybook since"], 1)

    def test_windows_line_ends_and_unreadable_notes(self):
        put(self.src, "Calendar/20261223.txt", b"# crlf\r\n* task\r\n")
        put(self.src, "Notes/locked.md", "secret\n")
        os.chmod(os.path.join(self.src, "Notes/locked.md"), 0)
        job = self.run_import()
        os.chmod(os.path.join(self.src, "Notes/locked.md"), 0o600)
        self.assertEqual(get(self.dest, "daily/2026/2026-12-23/note.md"), "# crlf\n* [ ] task\n")
        self.assertEqual(job.count["could not be read"], 1)
        self.assertEqual(get(self.dest, "book/root.md"), "root\n")
        self.assertTrue(os.path.exists(os.path.join(self.dest, noteplan.MANIFEST)))

    def test_two_notes_with_the_same_text_get_a_file_each(self):
        put(self.src, "Notes/idea 1.md", "same text\n")
        put(self.src, "Notes/idea#1.txt", "same text\n")
        job = self.run_import()
        self.assertEqual(get(self.dest, "book/idea 1.md"), "same text\n")
        self.assertEqual(get(self.dest, "book/idea 1 2.md"), "same text\n")
        self.assertNotEqual(job.manifest["Notes/idea 1.md"]["to"], job.manifest["Notes/idea#1.txt"]["to"])

    def test_a_folder_spelled_in_other_capitals_is_still_inside(self):
        nested = os.path.join(self.src.upper() if os.path.exists(self.src.upper()) else self.src, "Notes", "out")
        self.assertTrue(noteplan.inside(nested, self.src))
        self.assertFalse(noteplan.inside(self.dest, self.src))
        self.assertFalse(noteplan.inside(self.src, self.dest))


if __name__ == "__main__":
    unittest.main()
