package vault

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func open(t *testing.T, dir string) *Vault {
	t.Helper()
	v, err := Open(dir)
	if err != nil {
		t.Fatal(err)
	}
	v.Settle = 0
	t.Cleanup(func() { v.Close() })
	return v
}

func put(t *testing.T, v *Vault, path, base, content string) Result {
	t.Helper()
	r, err := v.Put(path, base, []byte(content), "test", "")
	if err != nil {
		t.Fatal(err)
	}
	return r
}

func disk(t *testing.T, v *Vault, path string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(v.Root, path))
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func clean(t *testing.T, v *Vault) {
	t.Helper()
	if _, problems := Verify(v.Root); len(problems) > 0 {
		t.Fatalf("verify: %v", problems)
	}
}

func TestPutThenEditThenMerge(t *testing.T) {
	v := open(t, t.TempDir())
	r1 := put(t, v, "book/a.md", "", "one\ntwo\n")
	if disk(t, v, "book/a.md") != "one\ntwo\n" || r1.Merged {
		t.Fatal("first write")
	}
	r2 := put(t, v, "book/a.md", r1.Hash, "one\ntwo\nthree\n")
	// A second device still on r1 edits the first line.
	r3 := put(t, v, "book/a.md", r1.Hash, "ONE\ntwo\n")
	if !r3.Merged || *r3.Content != "ONE\ntwo\nthree\n" || disk(t, v, "book/a.md") != *r3.Content {
		t.Fatalf("merge: %+v", r3)
	}
	// It kept typing while that request was out, on top of what it sent.
	r4 := put(t, v, "book/a.md", r3.Sent, "ONE\ntwo\nfour\n")
	if *r4.Content != "ONE\ntwo\nthree\nfour\n" {
		t.Fatalf("rebase through the server: %q", *r4.Content)
	}
	h, _ := v.History("book/a.md")
	if len(h) != 6 || !h[2].Side || h[3].Via != "merge" || h[3].Merge != r3.Sent || h[1].Hash != r2.Hash {
		t.Fatalf("history: %+v", h)
	}
	// Sending what is already there changes nothing.
	if r := put(t, v, "book/a.md", r1.Hash, *r4.Content); r.Seq != r4.Seq || r.Merged {
		t.Fatalf("no-op: %+v", r)
	}
	clean(t, v)
}

func TestDeleteLosesToEdit(t *testing.T) {
	v := open(t, t.TempDir())
	r1 := put(t, v, "a.md", "", "x\n")
	r2 := put(t, v, "a.md", r1.Hash, "x\ny\n")
	if r, _ := v.Delete("a.md", r1.Hash, "test", ""); r.Hash != r2.Hash || *r.Content != "x\ny\n" {
		t.Fatalf("stale delete went through: %+v", r)
	}
	if r, _ := v.Delete("a.md", r2.Hash, "test", ""); r.Hash != "" {
		t.Fatal("delete")
	}
	if _, _, err := v.Read("a.md"); !errors.Is(err, ErrNotFound) {
		t.Fatal("still readable")
	}
	// An edit made before the delete arrived brings the file back.
	if r := put(t, v, "a.md", r2.Hash, "x\ny\nz\n"); r.Merged || disk(t, v, "a.md") != "x\ny\nz\n" {
		t.Fatalf("edit after delete: %+v", r)
	}
	clean(t, v)
}

func TestEditsOnDiskBecomeVersions(t *testing.T) {
	v := open(t, t.TempDir())
	r1 := put(t, v, "daily/2026/2026-12-26/note.md", "", "hello\n")
	// An agent appends with plain >>, an editor rewrites in place.
	f, _ := os.OpenFile(filepath.Join(v.Root, "daily/2026/2026-12-26/note.md"), os.O_APPEND|os.O_WRONLY, 0)
	f.WriteString("from an agent\n")
	f.Close()
	os.WriteFile(filepath.Join(v.Root, "daily/2026/2026-12-26/hermes.md"), []byte("- did a thing\n"), 0o644)
	os.WriteFile(filepath.Join(v.Root, ".hidden"), []byte("x"), 0o644)
	os.WriteFile(filepath.Join(v.Root, "bad:name.md"), []byte("x"), 0o644)
	if err := v.Scan(); err != nil {
		t.Fatal(err)
	}
	_, _, list, _ := v.Changes(context.Background(), 0, "", 0)
	var paths []string
	for _, c := range list {
		paths = append(paths, c.Path)
	}
	today := DayDir(v.Today()) + "/note.md"
	if got := strings.Join(paths, " "); !strings.Contains(got, "hermes.md") || strings.Contains(got, "hidden") || strings.Contains(got, "bad") || !strings.Contains(got, today) {
		t.Fatalf("files: %v", paths)
	}
	// A device that still has r1 merges with what the agent wrote.
	r := put(t, v, "daily/2026/2026-12-26/note.md", r1.Hash, "hello\nfrom the phone\n")
	if *r.Content != "hello\nfrom an agent\nfrom the phone\n" {
		t.Fatalf("merge with disk edit: %q", *r.Content)
	}
	// A write through the API never overwrites an edit the scanner has not seen yet.
	os.WriteFile(filepath.Join(v.Root, "daily/2026/2026-12-26/note.md"), []byte(*r.Content+"unscanned\n"), 0o644)
	r = put(t, v, "daily/2026/2026-12-26/note.md", r.Hash, *r.Content+"typed\n")
	if !strings.Contains(*r.Content, "unscanned\n") || !strings.Contains(*r.Content, "typed\n") {
		t.Fatalf("unscanned edit lost: %q", *r.Content)
	}
	os.Remove(filepath.Join(v.Root, "daily/2026/2026-12-26/hermes.md"))
	v.Scan()
	if _, _, err := v.Read("daily/2026/2026-12-26/hermes.md"); !errors.Is(err, ErrNotFound) {
		t.Fatal("delete on disk not noticed")
	}
	clean(t, v)
}

func TestAppendAndNames(t *testing.T) {
	v := open(t, t.TempDir())
	v.Append("daily/2026/2026-12-26/hermes.md", []byte("one"), "hermes", "")
	v.Append("daily/2026/2026-12-26/hermes.md", []byte("two\n"), "hermes", "")
	if disk(t, v, "daily/2026/2026-12-26/hermes.md") != "one\ntwo\n" {
		t.Fatal("append")
	}
	put(t, v, "book/ideas/Plotter.md", "", "x")
	put(t, v, "book/ideas/camera.md", "", "y")
	for _, bad := range []string{"book/ideas/plotter.md", "Book/other.md", "../x", "/abs", "a//b", ".git/config", "x/.hidden", "con:.md", "trailing ", "tilde~"} {
		if _, err := v.Put(bad, "", []byte("z"), "test", ""); err == nil {
			t.Errorf("%q was accepted", bad)
		}
	}
	// NFD and NFC spellings are the same path.
	put(t, v, "book/ideee\u0308n.md", "", "nfd")
	if disk(t, v, "book/idee\u00ebn.md") != "nfd" {
		t.Fatal("not normalized")
	}
	// Renaming in Finder is a delete and a new file; emptied folders go too.
	os.MkdirAll(filepath.Join(v.Root, "book/projects"), 0o755)
	os.Rename(filepath.Join(v.Root, "book/ideas/Plotter.md"), filepath.Join(v.Root, "book/projects/plotter.md"))
	v.Scan()
	if _, _, err := v.Read("book/ideas/Plotter.md"); !errors.Is(err, ErrNotFound) || disk(t, v, "book/projects/plotter.md") != "x" {
		t.Fatal("rename on disk", err)
	}
	if r, _ := v.Delete("book/ideas/camera.md", Sum([]byte("y")), "test", ""); r.Hash != "" {
		t.Fatal("delete")
	}
	if _, err := os.Stat(filepath.Join(v.Root, "book/ideas")); err == nil {
		t.Fatal("empty folder left behind")
	}
	clean(t, v)
}

func TestBinaryFilesLastWriterWins(t *testing.T) {
	v := open(t, t.TempDir())
	r1 := put(t, v, "img.png", "", "\x89PNG\x00one")
	put(t, v, "img.png", r1.Hash, "\x89PNG\x00two")
	r3 := put(t, v, "img.png", r1.Hash, "\x89PNG\x00three")
	if r3.Merged || r3.Flag != "lww" || disk(t, v, "img.png") != "\x89PNG\x00three" {
		t.Fatalf("%+v", r3)
	}
	if h, _ := v.History("img.png"); len(h) != 3 {
		t.Fatal("the overwritten version must stay in history")
	}
}

func TestSurvivesCrashesAndNoticesTampering(t *testing.T) {
	dir := t.TempDir()
	v := open(t, dir)
	r := put(t, v, "a.md", "", "one\n")
	put(t, v, "a.md", r.Hash, "one\ntwo\n")
	v.Close()
	log := filepath.Join(dir, ".daybook", "log.jsonl")
	whole, _ := os.ReadFile(log)

	// Power cut halfway through writing a log line.
	os.WriteFile(log, append(whole, []byte(`{"seq":3,"path":"b.md","ha`)...), 0o644)
	v = open(t, dir)
	if _, h, _ := v.Read("a.md"); h.Seq != 2 {
		t.Fatal("torn line not dropped")
	}
	put(t, v, "b.md", "", "after the crash\n")
	clean(t, v)
	v.Close()

	// Power cut after the file was written but before the log line: the scan picks it up.
	os.WriteFile(filepath.Join(dir, "a.md"), []byte("one\ntwo\nthree\n"), 0o644)
	v = open(t, dir)
	v.Scan()
	if h, _ := v.History("a.md"); h[len(h)-1].By != "fs" {
		t.Fatal("file ahead of the log was not adopted")
	}
	clean(t, v)
	v.Close()

	// Someone edits history.
	whole, _ = os.ReadFile(log)
	os.WriteFile(log, []byte(strings.Replace(string(whole), `"by":"test"`, `"by":"eve"`, 1)), 0o644)
	if _, err := Open(dir); err == nil || !strings.Contains(err.Error(), "damaged") {
		t.Fatalf("tampered log opened: %v", err)
	}
	os.WriteFile(log, whole, 0o644)

	// A stored version rots.
	obj := filepath.Join(dir, ".daybook", "objects", r.Hash[:2], r.Hash[2:])
	os.Chmod(obj, 0o644)
	os.WriteFile(obj, []byte("rot"), 0o644)
	if _, problems := Verify(dir); len(problems) != 1 {
		t.Fatalf("rot not found: %v", problems)
	}
}

func TestOneServerPerVault(t *testing.T) {
	dir := t.TempDir()
	open(t, dir)
	if _, err := Open(dir); err == nil {
		t.Fatal("second open succeeded")
	}
}

func TestUnmountedFolderIsNotAMassDelete(t *testing.T) {
	dir := t.TempDir()
	v := open(t, dir)
	put(t, v, "a.md", "", "x")
	os.Rename(dir, dir+"-gone")
	os.Mkdir(dir, 0o755)
	if err := v.Scan(); !errors.Is(err, ErrGone) {
		t.Fatalf("scan of an empty mount point: %v", err)
	}
	if _, _, list, _ := v.Changes(context.Background(), 0, "", 0); len(list) != 1 {
		t.Fatal("file was marked deleted")
	}
}

func TestSearch(t *testing.T) {
	v := open(t, t.TempDir())
	put(t, v, "daily/2026/2026-12-24/note.md", "", "- [ ] Print the GANTRY brackets\nplotter rails arrived\n")
	put(t, v, "daily/2026/2026-12-26/note.md", "", "rails for the gantry: Één meter\n")
	put(t, v, "book/a.md", "", "nothing here\n")
	got := v.Search("gantry RAILS", "", 10)
	if len(got) != 1 || got[0].Path != "daily/2026/2026-12-26/note.md" || got[0].Line != 1 {
		t.Fatalf("all words on one line, any case: %+v", got)
	}
	if got := v.Search("gantry", "", 10); len(got) != 2 || got[0].Path < got[1].Path {
		t.Fatalf("newest first: %+v", got)
	}
	if got := v.Search("één", "", 10); len(got) != 1 {
		t.Fatalf("letters beyond ascii: %+v", got)
	}
	if got := v.Search("gantry", "book/", 10); len(got) != 0 {
		t.Fatalf("prefix: %+v", got)
	}
}

func TestReadingInAnotherCaseLeavesNoTrace(t *testing.T) {
	v := open(t, t.TempDir())
	r := put(t, v, "book/a.md", "", "a\n")
	if _, _, err := v.Read("Book/A.md"); !errors.Is(err, ErrNotFound) {
		t.Fatal(err)
	}
	put(t, v, "book/a.md", r.Hash, "b\n")
}

func TestFileWithoutVersionIsNotOverwritten(t *testing.T) {
	v := open(t, t.TempDir())
	v.MaxSize = 100
	big := strings.Repeat("x", 200)
	os.WriteFile(filepath.Join(v.Root, "big.md"), []byte(big), 0o644)
	if _, err := v.Put("big.md", "", []byte("small\n"), "test", ""); !errors.Is(err, ErrTooLarge) {
		t.Fatal(err)
	}
	if _, err := v.Append("big.md", []byte("small\n"), "test", ""); !errors.Is(err, ErrTooLarge) {
		t.Fatal(err)
	}
	if disk(t, v, "big.md") != big {
		t.Fatal("overwritten")
	}
}

func TestWritesOnDiskSurviveWritesThroughTheAPI(t *testing.T) {
	v := open(t, t.TempDir())
	put(t, v, "a.md", "", "")
	done := make(chan int)
	go func() {
		n := 0
		for i := range 100 {
			if f, err := os.OpenFile(filepath.Join(v.Root, "a.md"), os.O_APPEND|os.O_WRONLY, 0); err == nil {
				fmt.Fprintf(f, "disk %d\n", i)
				f.Close()
				n++
			}
			time.Sleep(3 * time.Millisecond)
		}
		done <- n
	}()
	sent := 0
	for wrote := -1; wrote < 0; {
		if _, err := v.Append("a.md", []byte("api\n"), "test", ""); err == nil {
			sent++
		} else if !errors.Is(err, ErrBusy) {
			t.Fatal(err)
		}
		select {
		case wrote = <-done:
			got := disk(t, v, "a.md")
			if n := strings.Count(got, "api\n"); n != sent {
				t.Fatalf("%d of %d lines through the API", n, sent)
			}
			// The moment between the last look and the rename cannot be closed from here.
			if n := strings.Count(got, "disk "); n < wrote-5 {
				t.Fatalf("%d of %d lines written on disk", n, wrote)
			}
		default:
		}
	}
}

func TestLinkedFolderIsOutOfReach(t *testing.T) {
	v := open(t, t.TempDir())
	out := t.TempDir()
	os.WriteFile(filepath.Join(out, "secret.txt"), []byte("s"), 0o644)
	os.Symlink(out, filepath.Join(v.Root, "link"))
	if _, _, err := v.Read("link/secret.txt"); !errors.Is(err, ErrPath) {
		t.Fatal(err)
	}
	if _, err := v.Put("link/new.md", "", []byte("x"), "test", ""); !errors.Is(err, ErrPath) {
		t.Fatal(err)
	}
}

func TestDecomposedNamesAreTakenIn(t *testing.T) {
	v := open(t, t.TempDir())
	os.MkdirAll(filepath.Join(v.Root, "book/cafe\u0301"), 0o755)
	os.WriteFile(filepath.Join(v.Root, "book/cafe\u0301/re\u0301sume\u0301.md"), []byte("x\n"), 0o644)
	for range 2 {
		if err := v.Scan(); err != nil {
			t.Fatal(err)
		}
	}
	if data, _, err := v.Read("book/caf\u00e9/r\u00e9sum\u00e9.md"); err != nil || string(data) != "x\n" {
		t.Fatalf("%q %v", data, err)
	}
}

func TestPrivateFileStaysPrivate(t *testing.T) {
	v := open(t, t.TempDir())
	p := filepath.Join(v.Root, "a.md")
	os.WriteFile(p, []byte("a\n"), 0o600)
	if _, err := v.Append("a.md", []byte("b"), "test", ""); err != nil {
		t.Fatal(err)
	}
	if fi, _ := os.Stat(p); fi.Mode().Perm() != 0o600 {
		t.Fatal(fi.Mode())
	}
}
