package cli

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"fmt"
	"io"
	"io/fs"
	mrand "math/rand"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"daybook/server/api"
	"daybook/server/keys"
	"daybook/server/vault"
)

type world struct {
	t    *testing.T
	v    *vault.Vault
	reg  *keys.Registry
	url  string
	sync []*Syncer
}

// newWorld starts a real server on a temp vault and pairs n devices with it.
func newWorld(t *testing.T, n int) *world {
	v, err := vault.Open(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	v.Settle = 0
	reg := &keys.Registry{Dir: v.Meta()}
	ts := httptest.NewServer((&api.Server{V: v, Keys: reg}).Handler())
	t.Cleanup(func() { ts.Close(); v.Close() })
	w := &world{t: t, v: v, reg: reg, url: ts.URL}
	for i := range n {
		w.sync = append(w.sync, &Syncer{C: w.pair(fmt.Sprintf("device-%d", i), "device"), Dir: t.TempDir()})
	}
	return w
}

func (w *world) pair(name, kind string) *Client {
	w.t.Helper()
	code, _ := w.reg.NewCode(1e12, "")
	pub, priv, _ := ed25519.GenerateKey(rand.Reader)
	if _, err := (&Client{URL: w.url}).Pair(context.Background(), code, name, kind, pub); err != nil {
		w.t.Fatal(err)
	}
	return &Client{URL: w.url, Name: name, Key: priv}
}

// settle syncs everyone until nothing moves any more.
func (w *world) settle() {
	w.t.Helper()
	for round := 0; ; round++ {
		if err := w.v.Scan(); err != nil {
			w.t.Fatal(err)
		}
		moved := false
		for _, s := range w.sync {
			m, err := s.Sync(context.Background(), 0)
			if err != nil {
				w.t.Fatal(err)
			}
			moved = moved || m
		}
		if !moved {
			return
		}
		if round > 50 {
			w.t.Fatal("sync does not settle")
		}
	}
}

func tree(dir string) map[string]string {
	out := map[string]string{}
	filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if d.IsDir() && strings.HasPrefix(d.Name(), ".") {
			return fs.SkipDir
		}
		if d.Type().IsRegular() {
			b, _ := os.ReadFile(p)
			rel, _ := filepath.Rel(dir, p)
			out[filepath.ToSlash(rel)] = string(b)
		}
		return nil
	})
	return out
}

func (w *world) identical() map[string]string {
	w.t.Helper()
	want := tree(w.v.Root)
	for i, s := range w.sync {
		got := tree(s.Dir)
		if len(got) != len(want) {
			w.t.Fatalf("device %d has %d files, server has %d", i, len(got), len(want))
		}
		for p, c := range want {
			if got[p] != c {
				w.t.Fatalf("device %d differs in %s:\n%q\nserver:\n%q", i, p, got[p], c)
			}
		}
	}
	if _, problems := vault.Verify(w.v.Root); len(problems) > 0 {
		w.t.Fatalf("verify: %v", problems)
	}
	return want
}

func write(dir, path, content string) {
	p := filepath.Join(dir, path)
	os.MkdirAll(filepath.Dir(p), 0o755)
	os.WriteFile(p, []byte(content), 0o644)
}

func TestTwoDevicesEditOffline(t *testing.T) {
	w := newWorld(t, 2)
	a, b := w.sync[0].Dir, w.sync[1].Dir
	write(a, "daily/2026/2026-12-26/note.md", "# saturday\n- [ ] groceries\n- [ ] call mum\n")
	w.settle()
	// Both go offline and edit different lines of the same note.
	write(a, "daily/2026/2026-12-26/note.md", "# saturday\n- [x] groceries\n- [ ] call mum\n")
	write(b, "daily/2026/2026-12-26/note.md", "# saturday\n- [ ] groceries\n- [ ] call mum\n- [ ] fix bike\n")
	// Meanwhile one deletes a note the other edits, and an agent writes on the server's disk.
	write(a, "book/plan.md", "v1\n")
	w.settle()
	os.Remove(filepath.Join(a, "book/plan.md"))
	write(b, "book/plan.md", "v1\nv2\n")
	write(w.v.Root, "daily/2026/2026-12-26/hermes.md", "- 09:00 backed up the nas\n")
	w.settle()
	got := w.identical()
	if got["daily/2026/2026-12-26/note.md"] != "# saturday\n- [x] groceries\n- [ ] call mum\n- [ ] fix bike\n" {
		t.Fatalf("merge: %q", got["daily/2026/2026-12-26/note.md"])
	}
	if got["book/plan.md"] != "v1\nv2\n" || got["daily/2026/2026-12-26/hermes.md"] == "" {
		t.Fatalf("edit should beat delete, agent file should arrive: %v", got)
	}
	// A plain delete goes everywhere.
	os.Remove(filepath.Join(b, "book/plan.md"))
	w.settle()
	if _, there := w.identical()["book/plan.md"]; there {
		t.Fatal("delete did not travel")
	}
}

// Many devices and the server's own disk make random edits with random,
// partial syncs in between. In the end everyone must hold the same files,
// and no line anyone ever added may be missing or doubled.
func TestRandomEditsConverge(t *testing.T) {
	for seed := int64(1); seed <= 6; seed++ {
		w := newWorld(t, 3)
		r := mrand.New(mrand.NewSource(seed))
		dirs := []string{w.v.Root, w.sync[0].Dir, w.sync[1].Dir, w.sync[2].Dir}
		paths := []string{"daily/2026/2026-12-26/note.md", "daily/2026/2026-12-26/hermes.md", "book/a.md", "book/deep/b.md", "book/deep/c.txt"}
		added := map[string]string{} // line -> path
		for step := range 150 {
			dir, path := dirs[r.Intn(len(dirs))], paths[r.Intn(len(paths))]
			old, _ := os.ReadFile(filepath.Join(dir, path))
			ls := strings.SplitAfter(string(old), "\n")
			ls = ls[:len(ls)-1]
			line := fmt.Sprintf("s%d-%d\n", seed, step)
			at := r.Intn(len(ls) + 1)
			ls = append(ls[:at], append([]string{line}, ls[at:]...)...)
			write(dir, path, strings.Join(ls, ""))
			added[line] = path
			switch r.Intn(4) {
			case 0:
				w.v.Scan()
			case 1, 2:
				if _, err := w.sync[r.Intn(3)].Sync(context.Background(), 0); err != nil {
					t.Fatal(err)
				}
			}
		}
		w.settle()
		got := w.identical()
		for line, path := range added {
			if n := strings.Count(got[path], line); n != 1 {
				t.Fatalf("seed %d: line %q is in %s %d times", seed, line, path, n)
			}
		}
	}
}

// The same, with deletes and line removals thrown in: nothing to count, but
// everyone must still agree and the log must hold up.
func TestRandomChaosConverges(t *testing.T) {
	for seed := int64(1); seed <= 6; seed++ {
		w := newWorld(t, 3)
		r := mrand.New(mrand.NewSource(seed))
		dirs := []string{w.v.Root, w.sync[0].Dir, w.sync[1].Dir, w.sync[2].Dir}
		paths := []string{"note.md", "book/a.md", "book/deep/b.md", "book/deep/more/c.md"}
		for step := range 200 {
			dir, path := dirs[r.Intn(len(dirs))], paths[r.Intn(len(paths))]
			old, err := os.ReadFile(filepath.Join(dir, path))
			ls := strings.SplitAfter(string(old), "\n")
			ls = ls[:len(ls)-1]
			switch k := r.Intn(10); {
			case k == 0 && err == nil:
				os.Remove(filepath.Join(dir, path))
			case k <= 2 && len(ls) > 0:
				at := r.Intn(len(ls))
				write(dir, path, strings.Join(append(ls[:at], ls[at+1:]...), ""))
			case k == 3 && len(ls) > 0:
				ls[r.Intn(len(ls))] = fmt.Sprintf("changed %d\n", step)
				write(dir, path, strings.Join(ls, ""))
			default:
				write(dir, path, string(old)+fmt.Sprintf("line %d\n", step))
			}
			switch r.Intn(4) {
			case 0:
				w.v.Scan()
			case 1, 2:
				if _, err := w.sync[r.Intn(3)].Sync(context.Background(), 0); err != nil {
					t.Fatal(err)
				}
			}
		}
		w.settle()
		w.identical()
	}
}

func TestServerRestoredFromBackupDeletesNothing(t *testing.T) {
	w := newWorld(t, 1)
	dir := w.sync[0].Dir
	write(dir, "a.md", "a\n")
	write(dir, "b.md", "b\n")
	w.settle()
	// Pretend the device is far ahead of the server it now talks to.
	w.sync[0].st.Seq += 1000
	w.settle()
	if got := w.identical(); len(got) != 3 { // a, b and today's note
		t.Fatalf("files after reset: %v", got)
	}
}

func (w *world) round(i int) error {
	_, err := w.sync[i].Sync(context.Background(), 0)
	return err
}

func (w *world) has(path, want string) {
	w.t.Helper()
	data, _, err := w.v.Read(path)
	if err != nil || string(data) != want {
		w.t.Fatalf("%s on the server: %q, %v", path, data, err)
	}
}

func TestEmptiedFolderDoesNotWipeTheServer(t *testing.T) {
	w := newWorld(t, 1)
	dir := w.sync[0].Dir
	for i := range 6 {
		write(dir, fmt.Sprintf("n%d.md", i), "a\n")
	}
	w.settle()
	os.RemoveAll(dir)
	os.Mkdir(dir, 0o755) // an unmounted disk looks like this
	for i := range 4 {
		if _, err := w.v.Put(fmt.Sprintf("new%d.md", i), "", []byte("from elsewhere\n"), "test", ""); err != nil {
			t.Fatal(err)
		}
		if err := w.round(0); err == nil {
			t.Fatal("expected a refusal")
		}
	}
	os.RemoveAll(dir)
	if err := w.round(0); err == nil {
		t.Fatal("expected a refusal without a folder")
	}
	w.has("n0.md", "a\n")
	if _, err := os.Stat(dir); err == nil {
		t.Fatal("made a folder that is not ours")
	}
}

func TestUnreadableFolderIsNotDeleted(t *testing.T) {
	if os.Getuid() == 0 {
		t.Skip("root reads everything")
	}
	w := newWorld(t, 1)
	dir := w.sync[0].Dir
	write(dir, "book/x/n.md", "a\n")
	write(dir, "b.md", "b\n")
	w.settle()
	os.Chmod(filepath.Join(dir, "book/x"), 0)
	defer os.Chmod(filepath.Join(dir, "book/x"), 0o755)
	write(dir, "b.md", "b2\n")
	for range 3 {
		w.round(0)
	}
	w.has("book/x/n.md", "a\n")
	w.has("b.md", "b2\n")
}

func TestOneRefusedFileDoesNotStopTheRest(t *testing.T) {
	w := newWorld(t, 2)
	dir := w.sync[0].Dir
	write(dir, "Plotter.md", "plot\n")
	write(dir, "thing.md", "thing\n")
	w.settle()
	os.Rename(filepath.Join(dir, "Plotter.md"), filepath.Join(dir, "plotter.md"))
	os.Remove(filepath.Join(dir, "thing.md"))
	write(dir, "thing.md/inside.md", "inside\n")
	write(dir, "a-big.md", strings.Repeat("x", 17<<20))
	write(dir, "z.md", "z\n")
	w.settle()
	w.has("plotter.md", "plot\n")
	w.has("thing.md/inside.md", "inside\n")
	w.has("z.md", "z\n")
	os.Remove(filepath.Join(dir, "a-big.md"))
	w.settle()
	w.identical()
}

func TestRenamedByCaseWhileEditedElsewhere(t *testing.T) {
	w := newWorld(t, 2)
	a, b := w.sync[0].Dir, w.sync[1].Dir
	write(a, "Plotter.md", "one\ntwo\n")
	w.settle()
	write(b, "Plotter.md", "one\ntwo\nthree\n")
	if err := w.round(1); err != nil {
		t.Fatal(err)
	}
	os.Rename(filepath.Join(a, "Plotter.md"), filepath.Join(a, "plotter.md"))
	// The rename goes out before the edit from b is seen here.
	if _, err := w.sync[0].push(context.Background()); err != nil {
		t.Fatal(err)
	}
	w.settle()
	w.has("plotter.md", "one\ntwo\nthree\n")
	w.identical()
}

// between changes answers on their way to the client.
type between struct {
	object func(hash string)
	edit   func(path string, body []byte) []byte
}

func (b between) RoundTrip(r *http.Request) (*http.Response, error) {
	res, err := http.DefaultTransport.RoundTrip(r)
	if err != nil {
		return res, err
	}
	if b.object != nil && strings.Contains(r.URL.Path, "/object/") {
		b.object(filepath.Base(r.URL.Path))
	}
	if b.edit != nil {
		body, _ := io.ReadAll(res.Body)
		body = b.edit(r.URL.Path, body)
		res.Body, res.ContentLength = io.NopCloser(bytes.NewReader(body)), int64(len(body))
	}
	return res, nil
}

func TestTamperedAnswerStaysInTheFolder(t *testing.T) {
	w := newWorld(t, 1)
	s := w.sync[0]
	if _, err := w.v.Put("inside.md", "", []byte("x\n"), "test", ""); err != nil {
		t.Fatal(err)
	}
	s.C.HTTP = &http.Client{Transport: between{edit: func(path string, body []byte) []byte {
		return bytes.ReplaceAll(body, []byte("inside.md"), []byte("../escaped.md"))
	}}}
	w.round(0)
	if _, err := os.Stat(filepath.Join(s.Dir, "../escaped.md")); err == nil {
		t.Fatal("wrote outside the folder")
	}
}

func TestDamagedVersionIsNotWritten(t *testing.T) {
	w := newWorld(t, 1)
	s := w.sync[0]
	write(s.Dir, "a.md", "mine\n")
	w.settle()
	if _, err := w.v.Put("a.md", vault.Sum([]byte("mine\n")), []byte("theirs\n"), "test", ""); err != nil {
		t.Fatal(err)
	}
	s.C.HTTP = &http.Client{Transport: between{edit: func(path string, body []byte) []byte {
		if strings.Contains(path, "/object/") {
			return []byte("<html>log in to the wifi</html>")
		}
		return body
	}}}
	write(s.Dir, "b.md", "b\n")
	if err := w.round(0); err != nil {
		t.Fatal(err)
	}
	w.has("b.md", "b\n")
	if got := tree(s.Dir)["a.md"]; got != "mine\n" {
		t.Fatalf("a.md: %q", got)
	}
	s.C.HTTP = nil
	w.settle()
	if got := w.identical()["a.md"]; got != "theirs\n" {
		t.Fatalf("a.md never arrived: %q", got)
	}
}

func TestEditDuringDownloadIsKept(t *testing.T) {
	w := newWorld(t, 1)
	s := w.sync[0]
	write(s.Dir, "a.md", "one\ntwo\n")
	w.settle()
	if _, err := w.v.Put("a.md", vault.Sum([]byte("one\ntwo\n")), []byte("zero\none\ntwo\n"), "test", ""); err != nil {
		t.Fatal(err)
	}
	s.C.HTTP = &http.Client{Transport: between{object: func(string) { write(s.Dir, "a.md", "one\ntwo\ntyped\n") }}}
	if err := w.round(0); err != nil {
		t.Fatal(err)
	}
	s.C.HTTP = nil
	w.settle()
	if got := w.identical()["a.md"]; got != "zero\none\ntwo\ntyped\n" {
		t.Fatalf("a.md: %q", got)
	}
}

func TestFolderInAnotherCase(t *testing.T) {
	w := newWorld(t, 2)
	a, b := w.sync[0].Dir, w.sync[1].Dir
	write(a, "book/one.md", "one\n")
	w.settle()
	os.Rename(filepath.Join(b, "book"), filepath.Join(b, "Book"))
	write(b, "Book/two.md", "two\n")
	for range 4 {
		w.round(0)
		w.round(1)
	}
	// Where the disk tells the two apart this is a real rename, elsewhere nothing happened.
	texts := map[string]int{}
	for _, text := range tree(w.v.Root) {
		texts[text]++
	}
	if texts["one\n"] != 1 || texts["two\n"] != 1 {
		t.Fatalf("on the server: %v", tree(w.v.Root))
	}
}

func TestRestoredServerThatMovedOn(t *testing.T) {
	w := newWorld(t, 1)
	dir := w.sync[0].Dir
	write(dir, "a.md", "a\n")
	w.settle()
	backup := t.TempDir()
	os.CopyFS(backup, os.DirFS(w.v.Root))
	write(dir, "late.md", "written after the backup\n")
	w.settle()
	// The restored server gets other changes until it is past where the device was.
	old, err := vault.Open(backup)
	if err != nil {
		t.Fatal(err)
	}
	defer old.Close()
	for i := range 5 {
		if _, err := old.Put(fmt.Sprintf("x%d.md", i), "", []byte("x\n"), "test", ""); err != nil {
			t.Fatal(err)
		}
	}
	reg := &keys.Registry{Dir: old.Meta()}
	ts := httptest.NewServer((&api.Server{V: old, Keys: reg}).Handler())
	defer ts.Close()
	w.sync[0].C.URL = ts.URL
	for range 4 {
		if err := w.round(0); err != nil {
			t.Fatal(err)
		}
	}
	if data, _, err := old.Read("late.md"); err != nil || string(data) != "written after the backup\n" {
		t.Fatalf("late.md was never sent again: %q %v", data, err)
	}
	if tree(dir)["x4.md"] != "x\n" {
		t.Fatal("the server's own changes did not arrive")
	}
}

func TestWhoMayDoWhat(t *testing.T) {
	w := newWorld(t, 1)
	ctx := context.Background()
	dev := w.sync[0].C
	agent := w.pair("hermes", "agent")

	if _, err := (&Client{URL: w.url}).Changes(ctx, 0, "", 0); err == nil {
		t.Fatal("unpaired client was let in")
	}
	stranger := *dev
	_, stranger.Key, _ = ed25519.GenerateKey(rand.Reader)
	if _, err := stranger.Changes(ctx, 0, "", 0); err == nil {
		t.Fatal("wrong key was let in")
	}
	if _, err := dev.Put(ctx, "book/a.md", "", []byte("hi\n")); err != nil {
		t.Fatal(err)
	}

	// An agent reads everything, appends to its own daily file, and nothing else.
	if data, _, err := agent.Get(ctx, "book/a.md"); err != nil || string(data) != "hi\n" {
		t.Fatal("agent cannot read", err)
	}
	if _, err := agent.Append(ctx, "daily/@today/@me.md", []byte("checked the mail"), true); err != nil {
		t.Fatal(err)
	}
	mine := vault.DayDir(w.v.Today()) + "/hermes.md"
	if data, _, _ := dev.Get(ctx, mine); !strings.HasSuffix(string(data), " checked the mail\n") || !strings.HasPrefix(string(data), "- ") {
		t.Fatalf("agent line: %q", data)
	}
	if _, err := agent.Put(ctx, "book/a.md", "", []byte("mine now")); err == nil {
		t.Fatal("agent overwrote a note")
	}
	if _, err := agent.Append(ctx, "daily/@today/note.md", []byte("x"), false); err == nil {
		t.Fatal("agent wrote to the base note")
	}
	for _, day := range []string{"daily/1999/1999-01-01", "daily/1999/2031-01-01"} {
		if _, err := agent.Append(ctx, day+"/hermes.md", []byte("x"), false); err == nil {
			t.Fatal("agent wrote to another day")
		}
	}
	if code, _ := w.reg.NewCode(1e12, "agent"); true {
		if _, err := (&Client{URL: w.url}).Pair(ctx, code, "sly", "device", nil); err == nil {
			t.Fatal("an agent's code paired a device")
		}
	}
	if _, err := agent.Delete(ctx, mine, ""); err == nil {
		t.Fatal("agent deleted its trail")
	}

	// A captured request cannot be sent again, or bent into another one.
	body := []byte("replayed\n")
	auth := "Bearer " + keys.Sign(dev.Name, dev.Key, "PUT", "/api/v1/file/book/r.md?base=", body)
	send := func(path, body string) int {
		req, _ := http.NewRequest("PUT", w.url+path, strings.NewReader(body))
		req.Header.Set("Authorization", auth)
		res, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		res.Body.Close()
		return res.StatusCode
	}
	if c := send("/api/v1/file/book/other.md?base=", string(body)); c != 401 {
		t.Fatal("signature accepted for another path", c)
	}
	if c := send("/api/v1/file/book/r.md?base=", "tampered\n"); c != 401 {
		t.Fatal("signature accepted for another body", c)
	}
	if c := send("/api/v1/file/book/r.md?base=", string(body)); c != 200 {
		t.Fatal("valid request refused", c)
	}
	if c := send("/api/v1/file/book/r.md?base=", string(body)); c != 401 {
		t.Fatal("replay accepted", c)
	}

	// Pairing codes work once; revoked devices are out.
	code, _ := w.reg.NewCode(1e12, "")
	if _, err := (&Client{URL: w.url}).Pair(ctx, code, "phone", "device", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := (&Client{URL: w.url}).Pair(ctx, code, "phone-2", "device", nil); err == nil {
		t.Fatal("code worked twice")
	}
	w.reg.Revoke(dev.Name)
	if _, err := dev.Changes(ctx, 0, "", 0); err == nil {
		t.Fatal("revoked device was let in")
	}

	// Every change a device made carries its signature in the log.
	signed := 0
	vault.Replay(w.v.Meta("log.jsonl"), func(e vault.Entry, _ int64) {
		if e.By != dev.Name {
			return
		}
		signed++
		if _, err := keys.Verify(e.Proof, func(string) ed25519.PublicKey { return dev.Key.Public().(ed25519.PublicKey) }); err != nil {
			t.Fatalf("entry %d has no valid proof: %v", e.Seq, err)
		}
	})
	if signed != 2 {
		t.Fatalf("expected 2 signed entries, got %d", signed)
	}
}
