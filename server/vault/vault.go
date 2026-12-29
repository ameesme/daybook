// Package vault is a folder of plain files with a memory.
//
// The files in the folder are the truth: edit them with anything. Next to them,
// in .daybook/, sit an append-only log of every change (log.jsonl) and a copy of
// every version (objects/, named by SHA-256). Nothing else is stored, and both
// can be rebuilt or thrown away without touching a note.
package vault

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode/utf8"

	"golang.org/x/text/unicode/norm"
)

var (
	ErrNotFound = errors.New("not found")
	ErrTooLarge = errors.New("file too large")
	ErrExists   = errors.New("already exists")
	ErrGone     = errors.New("vault marker missing: is the folder mounted?")
	ErrPath     = errors.New("bad path")
	ErrBusy     = errors.New("the file on the server's disk cannot be read right now")
	errMoved    = errors.New("file changed on disk")
)

// Entry is one line of the log. Each line carries the hash of the line before
// it, so the log cannot be edited without that showing.
type Entry struct {
	Seq    int64  `json:"seq"`
	Time   string `json:"time"`
	Path   string `json:"path"`
	Hash   string `json:"hash"` // content after the change; "" means deleted
	Size   int64  `json:"size"`
	Parent string `json:"parent,omitempty"` // content this change was made on top of
	Merge  string `json:"merge,omitempty"`  // second parent, when two edits were merged
	Side   bool   `json:"side,omitempty"`   // kept as a version, but never the current one
	By     string `json:"by"`               // device, agent, "fs" (edited on disk) or "daybook"
	Via    string `json:"via"`              // api, append, merge, fs, daily
	Flag   string `json:"flag,omitempty"`   // overlap, nobase, lww: how a merge went
	Proof  string `json:"proof,omitempty"`  // the device's signed request
	Prev   string `json:"prev"`
}

// Change is the current state of one path, as clients sync it.
type Change struct {
	Path string `json:"path"`
	Hash string `json:"hash"`
	Size int64  `json:"size"`
	Seq  int64  `json:"seq"`
	Time string `json:"time"`
	By   string `json:"by"`
}

// Result is what a write returns: the current version, and its text when that
// is not what the caller sent.
type Result struct {
	Hash    string  `json:"hash"`
	Seq     int64   `json:"seq"`
	Sent    string  `json:"sent,omitempty"`
	Merged  bool    `json:"merged,omitempty"`
	Flag    string  `json:"flag,omitempty"`
	Content *string `json:"content,omitempty"`
}

type stamp struct {
	mtime, size int64
	hash        string
}

type Vault struct {
	Root    string
	ID      string
	Loc     *time.Location
	MaxSize int64
	Settle  time.Duration // how long a file must be left alone before a scan reads it
	Logf    func(format string, args ...any)

	mu      sync.Mutex
	heads   map[string]Change
	live    map[string]string // lowercased path -> path, for files that exist
	hist    map[string][]int64
	seq     int64
	last    string
	log     *os.File
	lock    *os.File
	logLen  int64
	offs    []int64 // where each log line starts
	stat    map[string]stamp
	pending map[string]time.Time
	warned  map[string]bool
	wake    chan struct{}
	titles  map[string]title // what Titles read before, by path
}

func Sum(b []byte) string {
	s := sha256.Sum256(b)
	return hex.EncodeToString(s[:])
}

// Open opens the vault in root, creating its .daybook folder on first use.
func Open(root string) (*Vault, error) {
	root, err := filepath.Abs(root)
	if err != nil {
		return nil, err
	}
	v := &Vault{
		Root: root, Loc: time.Local, MaxSize: 16 << 20, Settle: 500 * time.Millisecond, Logf: func(string, ...any) {},
		heads: map[string]Change{}, live: map[string]string{}, hist: map[string][]int64{},
		stat: map[string]stamp{}, pending: map[string]time.Time{}, warned: map[string]bool{},
		wake: make(chan struct{}),
	}
	if err := os.MkdirAll(v.meta("objects"), 0o755); err != nil {
		return nil, err
	}
	// Two servers appending to one log would corrupt it.
	if v.lock, err = lockFile(v.meta("lock")); err != nil {
		return nil, fmt.Errorf("%s is in use by another daybook: %w", root, err)
	}
	id, err := os.ReadFile(v.meta("vault"))
	if errors.Is(err, fs.ErrNotExist) {
		r := make([]byte, 16)
		rand.Read(r)
		id = []byte(hex.EncodeToString(r) + "\n")
		err = WriteAtomic(v.meta("vault"), id)
	}
	if err != nil {
		return nil, err
	}
	v.ID = strings.TrimSpace(string(id))

	good, size, last, err := Replay(v.meta("log.jsonl"), func(e Entry, off int64) { v.apply(e, off) })
	if err != nil {
		return nil, err
	}
	if good < size {
		// A crash can cut the last line short. The files on disk are still whole,
		// so drop the partial line; the next scan logs whatever it described.
		if err := os.Truncate(v.meta("log.jsonl"), good); err != nil {
			return nil, err
		}
	}
	v.logLen, v.last = good, last
	v.log, err = os.OpenFile(v.meta("log.jsonl"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
	return v, err
}

func (v *Vault) Close() error {
	v.lock.Close()
	return v.log.Close()
}

// Replay reads a log, checks its chain, and calls fn for every entry. good is
// the length of the intact part; it is shorter than size only when the final
// line is incomplete.
func Replay(path string, fn func(e Entry, off int64)) (good, size int64, last string, err error) {
	f, err := os.Open(path)
	if errors.Is(err, fs.ErrNotExist) {
		return 0, 0, "", nil
	}
	if err != nil {
		return 0, 0, "", err
	}
	defer f.Close()
	r := bufio.NewReaderSize(f, 1<<16)
	seq := int64(0)
	for {
		line, rerr := r.ReadBytes('\n')
		size += int64(len(line))
		if len(line) > 0 {
			var e Entry
			body := bytes.TrimSuffix(line, []byte("\n"))
			bad := rerr != nil || json.Unmarshal(body, &e) != nil || e.Prev != last || e.Seq != seq+1
			if bad {
				if _, perr := r.Peek(1); rerr == nil && perr == nil {
					return good, size, last, fmt.Errorf("log is damaged at entry %d (byte %d)", seq+1, good)
				}
				rest, _ := io.Copy(io.Discard, r)
				return good, size + rest, last, nil
			}
			fn(e, good)
			last, seq = Sum(body), e.Seq
			good += int64(len(line))
		}
		if rerr != nil {
			return good, size, last, nil
		}
	}
}

func (v *Vault) meta(name ...string) string {
	return filepath.Join(append([]string{v.Root, ".daybook"}, name...)...)
}

func (v *Vault) abs(path string) string { return filepath.Join(v.Root, filepath.FromSlash(path)) }

// Meta is the path of a file in .daybook, for the things that live beside the log.
func (v *Vault) Meta(name ...string) string { return v.meta(name...) }

func (v *Vault) apply(e Entry, off int64) {
	v.seq, v.hist[e.Path] = e.Seq, append(v.hist[e.Path], off)
	v.offs = append(v.offs, off)
	if e.Side {
		return
	}
	v.heads[e.Path] = Change{e.Path, e.Hash, e.Size, e.Seq, e.Time, e.By}
	if key := strings.ToLower(e.Path); e.Hash != "" {
		v.live[key] = e.Path
	} else if v.live[key] == e.Path {
		delete(v.live, key)
	}
}

// record appends one entry to the log and wakes everyone waiting for changes.
func (v *Vault) record(e Entry) error {
	e.Seq, e.Prev = v.seq+1, v.last
	e.Time = time.Now().UTC().Format("2006-01-02T15:04:05.000Z")
	line, err := json.Marshal(e)
	if err != nil {
		return err
	}
	_, err = v.log.Write(append(line, '\n'))
	if err == nil {
		err = v.log.Sync()
	}
	if err != nil {
		// Half a line in the middle of the log would keep it from opening again.
		v.log.Truncate(v.logLen)
		return err
	}
	v.apply(e, v.logLen)
	v.last, v.logLen = Sum(line), v.logLen+int64(len(line))+1
	close(v.wake)
	v.wake = make(chan struct{})
	return nil
}

// WriteAtomic replaces a file in one step: readers see the old or the new content, never half.
func WriteAtomic(path string, data []byte) error { return WriteAtomicIf(path, data, nil) }

// WritePrivate is WriteAtomic for a file only its owner may read.
func WritePrivate(path string, data []byte) error {
	if _, err := os.Stat(path); errors.Is(err, fs.ErrNotExist) {
		if err := os.WriteFile(path, nil, 0o600); err != nil {
			return err
		}
		if err := WriteAtomic(path, data); err != nil {
			os.Remove(path)
			return err
		}
		return nil
	}
	return WriteAtomic(path, data)
}

// Lock holds a file until it is closed, against other processes too. It does not wait.
func Lock(path string) (*os.File, error) { return lockFile(path) }

// WriteAtomicIf asks once more right before the old content goes.
func WriteAtomicIf(path string, data []byte, ok func() error) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, ".daybook-tmp-")
	if err != nil {
		return err
	}
	_, err = f.Write(data)
	if err == nil {
		err = f.Sync()
	}
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err == nil {
		mode := fs.FileMode(0o644)
		if fi, serr := os.Stat(path); serr == nil {
			mode = fi.Mode().Perm()
		}
		err = os.Chmod(f.Name(), mode)
	}
	if err == nil && ok != nil {
		err = ok()
	}
	if err == nil {
		err = os.Rename(f.Name(), path)
	}
	if err != nil {
		os.Remove(f.Name())
		return err
	}
	// Without this a power cut can undo the rename after the log recorded it.
	if d, err := os.Open(dir); err == nil {
		d.Sync()
		d.Close()
	}
	return nil
}

func (v *Vault) putObject(data []byte) (string, error) {
	h := Sum(data)
	p := v.meta("objects", h[:2], h[2:])
	if _, err := os.Stat(p); err == nil {
		return h, nil
	}
	return h, WriteAtomic(p, data)
}

// Object returns one stored version, refusing a copy that no longer matches its name.
func (v *Vault) Object(hash string) ([]byte, error) {
	if len(hash) != 64 || strings.Trim(hash, "0123456789abcdef") != "" {
		return nil, ErrNotFound
	}
	data, err := os.ReadFile(v.meta("objects", hash[:2], hash[2:]))
	if err != nil {
		return nil, ErrNotFound
	}
	if Sum(data) != hash {
		return nil, fmt.Errorf("version %s is damaged on disk", hash[:12])
	}
	return data, nil
}

// writeLive puts content at path and remembers what it wrote, so the scanner
// does not mistake it for an edit from outside.
func (v *Vault) writeLive(path string, data []byte, hash string) error {
	err := WriteAtomicIf(v.abs(path), data, func() error {
		if v.settled(path) != nil {
			return errMoved
		}
		return nil
	})
	if err != nil {
		return err
	}
	if fi, err := os.Lstat(v.abs(path)); err == nil {
		v.stat[path] = stamp{fi.ModTime().UnixNano(), fi.Size(), hash}
	}
	return nil
}

// settled tells whether the log knows exactly what is on disk at path.
func (v *Vault) settled(path string) error {
	fi, err := os.Lstat(v.abs(path))
	head := v.head(path)
	switch {
	case errors.Is(err, fs.ErrNotExist) && head == "":
		return nil
	case err != nil:
		return ErrBusy
	case !fi.Mode().IsRegular():
		return fmt.Errorf("%w: %s is a folder", ErrExists, path)
	case fi.Size() > v.MaxSize:
		return ErrTooLarge
	}
	if c := v.stat[path]; head == "" || c.hash != head || c.mtime != fi.ModTime().UnixNano() || c.size != fi.Size() {
		return ErrBusy
	}
	return nil
}

// fresh logs what is on disk before a call works with it, and refuses a file it cannot keep a version of.
func (v *Vault) fresh(path string) error {
	for dir := filepath.Dir(v.abs(path)); dir != v.Root; dir = filepath.Dir(dir) {
		if fi, err := os.Lstat(dir); err == nil && fi.Mode()&fs.ModeSymlink != 0 {
			return fmt.Errorf("%w: links lead out of the notes folder", ErrPath)
		}
	}
	var err error
	for range 5 {
		if err = v.ingest(path, false); err != nil {
			return err
		}
		if err = v.settled(path); !errors.Is(err, ErrBusy) {
			return err
		}
	}
	return err
}

func (v *Vault) head(path string) string { return v.heads[path].Hash }

func (v *Vault) warn(path, why string) {
	if !v.warned[path] {
		v.warned[path] = true
		v.Logf("skipping %s: %s", path, why)
	}
}

// ingest brings the log up to date with one file on disk: whatever wrote it
// (an editor, an agent, cp) made a new version. With settle, a file that is
// still being written is left for the next scan.
func (v *Vault) ingest(path string, settle bool) error {
	head := v.head(path)
	fi, err := os.Lstat(v.abs(path))
	if err != nil || !fi.Mode().IsRegular() {
		if head == "" || (err != nil && !errors.Is(err, fs.ErrNotExist)) {
			return nil
		}
		delete(v.stat, path)
		return v.record(Entry{Path: path, Parent: head, By: "fs", Via: "fs"})
	}
	if fi.Size() > v.MaxSize {
		v.warn(path, "larger than the size limit")
		return nil
	}
	now, mt := time.Now(), fi.ModTime()
	age := now.Sub(mt)
	if c := v.stat[path]; c.hash == head && c.mtime == mt.UnixNano() && c.size == fi.Size() && age > 2*time.Second {
		return nil
	}
	if settle && age < v.Settle {
		first, ok := v.pending[path]
		if !ok {
			v.pending[path] = now
			return nil
		}
		if now.Sub(first) < 5*time.Second {
			return nil
		}
	}
	delete(v.pending, path)
	data, err := os.ReadFile(v.abs(path))
	if err != nil {
		return nil
	}
	if after, err := os.Lstat(v.abs(path)); err != nil || after.ModTime() != mt || after.Size() != int64(len(data)) {
		return nil
	}
	h := Sum(data)
	v.stat[path] = stamp{mt.UnixNano(), int64(len(data)), h}
	if h == head {
		return nil
	}
	if _, err := v.putObject(data); err != nil {
		return err
	}
	return v.record(Entry{Path: path, Hash: h, Size: int64(len(data)), Parent: head, By: "fs", Via: "fs"})
}

// Scan walks the folder and logs everything that changed on disk since the
// last look, then makes sure today has a note.
func (v *Vault) Scan() error {
	v.mu.Lock()
	defer v.mu.Unlock()
	if _, err := os.Stat(v.meta("vault")); err != nil {
		return ErrGone // never read an unmounted folder as "everything was deleted"
	}
	seen := map[string]bool{}
	var decomposed []string
	var failed error
	filepath.WalkDir(v.Root, func(p string, d fs.DirEntry, err error) error {
		if err != nil || p == v.Root {
			return nil
		}
		// A big scan must not keep everyone waiting.
		v.mu.Unlock()
		v.mu.Lock()
		if strings.HasPrefix(d.Name(), ".") {
			if d.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		if !d.Type().IsRegular() {
			return nil
		}
		rel, _ := filepath.Rel(v.Root, p)
		rel = filepath.ToSlash(rel)
		if clean, err := CleanPath(rel); err != nil {
			v.warn(rel, err.Error())
		} else if clean != rel {
			decomposed = append(decomposed, rel)
		} else if other := caseClash(rel, v.live); other != "" {
			v.warn(rel, "differs only by case from "+other)
		} else {
			seen[rel] = true
			if err := v.ingest(rel, true); err != nil {
				failed = err
			}
		}
		return nil
	})
	for _, rel := range decomposed {
		v.compose(rel)
	}
	var gone []string
	for path, h := range v.heads {
		if h.Hash != "" && !seen[path] {
			gone = append(gone, path)
		}
	}
	for _, path := range gone {
		if err := v.ingest(path, false); err != nil {
			failed = err
		}
	}
	if failed != nil {
		return failed
	}
	return v.today()
}

// compose renames a file whose accents are stored as separate characters, as some Mac software does, to the spelling the vault uses.
func (v *Vault) compose(rel string) {
	segs := strings.Split(rel, "/")
	for i, seg := range segs {
		clean := norm.NFC.String(seg)
		if clean == seg {
			continue
		}
		from := filepath.Join(v.Root, filepath.Join(segs[:i]...), seg)
		to := filepath.Join(v.Root, filepath.Join(segs[:i]...), clean)
		old, err := os.Lstat(from)
		if err != nil {
			return
		}
		if there, err := os.Lstat(to); err == nil && !os.SameFile(old, there) {
			v.warn(rel, "another file has the same name")
			return
		}
		if err := os.Rename(from, to); err != nil {
			v.warn(rel, err.Error())
			return
		}
		segs[i] = clean
	}
}

// today creates the day's base note, empty, the first time the day is seen.
func (v *Vault) today() error {
	path := DayDir(time.Now().In(v.Loc)) + "/note.md"
	if _, seen := v.heads[path]; seen {
		return nil
	}
	if _, err := os.Lstat(v.abs(path)); err == nil {
		return nil
	}
	h, err := v.putObject(nil)
	if err == nil {
		err = v.writeLive(path, nil, h)
	}
	if err != nil {
		return err
	}
	return v.record(Entry{Path: path, Hash: h, By: "daybook", Via: "daily"})
}

// Today is the server's date, the one "@today" stands for.
func (v *Vault) Today() time.Time { return time.Now().In(v.Loc) }

func (v *Vault) check(path string) (string, error) {
	path, err := CleanPath(path)
	if err != nil {
		return "", err
	}
	if other := caseClash(path, v.live); other != "" {
		return "", fmt.Errorf("%w: %s differs only by case", ErrExists, other)
	}
	return path, nil
}

func asText(b []byte) *string {
	if !utf8.Valid(b) {
		return nil
	}
	s := string(b)
	return &s
}

// Read returns the current content of a file.
func (v *Vault) Read(path string) ([]byte, Change, error) {
	v.mu.Lock()
	defer v.mu.Unlock()
	path, err := v.check(path)
	if errors.Is(err, ErrExists) {
		err = ErrNotFound
	}
	if err != nil {
		return nil, Change{}, err
	}
	if err := v.fresh(path); err != nil {
		return nil, Change{}, err
	}
	h := v.heads[path]
	if h.Hash == "" {
		return nil, Change{}, ErrNotFound
	}
	data, err := os.ReadFile(v.abs(path))
	return data, h, err
}

// Put writes content that was edited on top of version base. If the file moved
// on in the meantime the two edits are merged, and the result comes back.
func (v *Vault) Put(path, base string, content []byte, by, proof string) (Result, error) {
	if int64(len(content)) > v.MaxSize {
		return Result{}, ErrTooLarge
	}
	v.mu.Lock()
	defer v.mu.Unlock()
	return again(func() (Result, error) { return v.put(path, base, content, by, proof) })
}

// again repeats a write that another program got in front of.
func again(write func() (Result, error)) (res Result, err error) {
	for range 8 {
		if res, err = write(); !errors.Is(err, errMoved) {
			return res, err
		}
	}
	return res, ErrBusy
}

func (v *Vault) put(path, base string, content []byte, by, proof string) (Result, error) {
	path, err := v.check(path)
	if err != nil {
		return Result{}, err
	}
	if err := v.fresh(path); err != nil {
		return Result{}, err
	}
	head := v.head(path)
	var side *Entry
	sent, err := v.putObject(content)
	if err != nil {
		return Result{}, err
	}
	res := Result{Hash: sent, Sent: sent}
	e := Entry{Path: path, Hash: sent, Size: int64(len(content)), Parent: head, By: by, Via: "api", Proof: proof}
	switch {
	case sent == head:
		res.Seq = v.heads[path].Seq
		return res, nil
	case base == head || head == "":
		// Nothing happened in between; or the file was deleted, and an edit beats a delete.
	default:
		cur, err := os.ReadFile(v.abs(path))
		if err != nil {
			return Result{}, err
		}
		merged := content
		if Mergeable(cur) && Mergeable(content) {
			old, _ := v.Object(base)
			if base != "" && (old == nil || !Mergeable(old)) {
				old, e.Flag = nil, "nobase"
			}
			m, overlap := Merge3(string(old), string(cur), string(content))
			if merged = []byte(m); overlap && e.Flag == "" {
				e.Flag = "overlap"
			}
		} else {
			e.Flag = "lww" // not text: the later write wins, the other stays in history
		}
		mh, err := v.putObject(merged)
		if err != nil {
			return Result{}, err
		}
		res.Hash, res.Flag, res.Merged = mh, e.Flag, mh != sent
		if res.Merged {
			res.Content = asText(merged)
		}
		if mh == head {
			res.Seq = v.heads[path].Seq
			return res, nil
		}
		if mh != sent {
			kept := e
			kept.Parent, kept.Side, kept.Flag = base, true, ""
			side = &kept
			e.Hash, e.Size, e.Merge, e.Via, e.Proof = mh, int64(len(merged)), sent, "merge", ""
		}
		content = merged
	}
	if err := v.writeLive(path, content, e.Hash); err != nil {
		return Result{}, err
	}
	if side != nil {
		if err := v.record(*side); err != nil {
			return Result{}, err
		}
	}
	if err := v.record(e); err != nil {
		return Result{}, err
	}
	res.Seq = v.seq
	return res, nil
}

// Append adds text to the end of a file, creating it if needed. Appends never
// conflict, which makes this the safe way for agents to write.
func (v *Vault) Append(path string, add []byte, by, proof string) (Result, error) {
	v.mu.Lock()
	defer v.mu.Unlock()
	return again(func() (Result, error) { return v.append(path, add, by, proof) })
}

func (v *Vault) append(path string, add []byte, by, proof string) (Result, error) {
	path, err := v.check(path)
	if err != nil {
		return Result{}, err
	}
	if err := v.fresh(path); err != nil {
		return Result{}, err
	}
	head := v.head(path)
	var cur []byte
	if head != "" {
		if cur, err = os.ReadFile(v.abs(path)); err != nil {
			return Result{}, err
		}
	}
	if len(cur) > 0 && cur[len(cur)-1] != '\n' {
		cur = append(cur, '\n')
	}
	cur = append(cur, add...)
	if len(add) > 0 && add[len(add)-1] != '\n' {
		cur = append(cur, '\n')
	}
	if int64(len(cur)) > v.MaxSize {
		return Result{}, ErrTooLarge
	}
	h, err := v.putObject(cur)
	if err == nil && h != head {
		if err = v.writeLive(path, cur, h); err == nil {
			err = v.record(Entry{Path: path, Hash: h, Size: int64(len(cur)), Parent: head, By: by, Via: "append", Proof: proof})
		}
	}
	return Result{Hash: h, Seq: v.heads[path].Seq}, err
}

// Delete removes a file, unless it changed since version base: then the edit
// wins and the current content comes back.
func (v *Vault) Delete(path, base, by, proof string) (Result, error) {
	v.mu.Lock()
	defer v.mu.Unlock()
	path, err := v.check(path)
	if errors.Is(err, ErrExists) {
		return Result{Seq: v.seq}, nil
	}
	if err != nil {
		return Result{}, err
	}
	if err := v.fresh(path); err != nil {
		return Result{}, err
	}
	head := v.heads[path]
	if head.Hash == "" {
		return Result{Seq: v.seq}, nil
	}
	if base != head.Hash {
		cur, err := os.ReadFile(v.abs(path))
		return Result{Hash: head.Hash, Seq: head.Seq, Merged: true, Content: asText(cur)}, err
	}
	if err := v.remove(path); err != nil {
		return Result{}, err
	}
	err = v.record(Entry{Path: path, Parent: head.Hash, By: by, Via: "api", Proof: proof})
	return Result{Seq: v.seq}, err
}

// remove deletes a file and the folders it leaves empty.
func (v *Vault) remove(path string) error {
	if err := os.Remove(v.abs(path)); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	delete(v.stat, path)
	for dir := filepath.Dir(v.abs(path)); dir != v.Root && os.Remove(dir) == nil; dir = filepath.Dir(dir) {
	}
	return nil
}

// Changes returns every path that changed after seq, waiting up to wait for
// something to happen. since 0 lists all files. reset means the caller's seq
// is from another life of this vault and it should start over. mark is the log
// line the caller saw at since: a restored backup that has moved on has another one there.
func (v *Vault) Changes(ctx context.Context, since int64, mark string, wait time.Duration) (seq int64, now string, out []Change, reset bool) {
	timeout := time.After(wait)
	for {
		v.mu.Lock()
		seq, wake, now := v.seq, v.wake, v.last
		other := mark != "" && since > 0 && since <= seq && v.mark(since) != mark
		for _, h := range v.heads {
			if h.Seq > since && (since > 0 || h.Hash != "") {
				out = append(out, h)
			}
		}
		v.mu.Unlock()
		if since > seq || other {
			return seq, now, nil, true
		}
		if len(out) > 0 || wait <= 0 {
			sort.Slice(out, func(i, j int) bool { return out[i].Seq < out[j].Seq })
			return seq, now, out, false
		}
		select {
		case <-wake:
		case <-timeout:
			return seq, now, nil, false
		case <-ctx.Done():
			return seq, now, nil, false
		}
	}
}

// mark is the hash of the log line of entry seq, which the line after it repeats.
func (v *Vault) mark(seq int64) string {
	if seq == v.seq {
		return v.last
	}
	f, err := os.Open(v.meta("log.jsonl"))
	if err != nil {
		return ""
	}
	defer f.Close()
	var e Entry
	json.NewDecoder(io.NewSectionReader(f, v.offs[seq], v.logLen-v.offs[seq])).Decode(&e)
	return e.Prev
}

// History lists every version of a path, oldest first.
func (v *Vault) History(path string) ([]Entry, error) {
	v.mu.Lock()
	offs := append([]int64(nil), v.hist[path]...)
	v.mu.Unlock()
	f, err := os.Open(v.meta("log.jsonl"))
	if err != nil {
		return nil, err
	}
	defer f.Close()
	out := make([]Entry, 0, len(offs))
	for _, off := range offs {
		if _, err := f.Seek(off, io.SeekStart); err != nil {
			return nil, err
		}
		var e Entry
		if err := json.NewDecoder(f).Decode(&e); err != nil {
			return nil, err
		}
		e.Proof, e.Prev = "", ""
		out = append(out, e)
	}
	return out, nil
}

type Match struct {
	Path string `json:"path"`
	Line int    `json:"line"`
	Text string `json:"text"`
}

// Search finds lines that contain every word of q, newest paths first. The
// vault is a folder of small text files, so reading them is the index: all
// cores read at once, and a file that lacks a word is dropped in one pass.
func (v *Vault) Search(q, prefix string, limit int) []Match {
	v.mu.Lock()
	var paths []string
	for _, p := range v.live {
		if strings.HasPrefix(p, prefix) {
			paths = append(paths, p)
		}
	}
	v.mu.Unlock()
	sort.Sort(sort.Reverse(sort.StringSlice(paths)))
	var words [][]byte
	for _, w := range strings.Fields(strings.ToLower(q)) {
		words = append(words, []byte(w))
	}
	if len(words) == 0 {
		return nil
	}
	has := func(b []byte) bool {
		for _, w := range words {
			if !bytes.Contains(b, w) {
				return false
			}
		}
		return true
	}
	scan := func(p string) (out []Match) {
		data, err := os.ReadFile(v.abs(p))
		if err != nil || !Mergeable(data) {
			return nil
		}
		low := bytes.ToLower(data)
		if !has(low) {
			return nil
		}
		if len(low) != len(data) { // rare letters change size when lowered; then go line by line
			low = nil
		}
		for n, off := 1, 0; off < len(data); n++ {
			end := bytes.IndexByte(data[off:], '\n')
			if end < 0 {
				end = len(data) - off
			}
			line := data[off : off+end]
			l := bytes.ToLower(line)
			if low != nil {
				l = low[off : off+end]
			}
			if has(l) {
				if len(line) > 300 {
					line = bytes.ToValidUTF8(line[:300], nil)
				}
				out = append(out, Match{p, n, string(line)})
			}
			off += end + 1
		}
		return out
	}
	var out []Match
	for len(paths) > 0 && len(out) < limit {
		batch := paths[:min(len(paths), 512)]
		paths = paths[len(batch):]
		found := make([][]Match, len(batch))
		var wg sync.WaitGroup
		next := int32(-1)
		for range runtime.NumCPU() {
			wg.Add(1)
			go func() {
				defer wg.Done()
				for i := int(atomic.AddInt32(&next, 1)); i < len(batch); i = int(atomic.AddInt32(&next, 1)) {
					found[i] = scan(batch[i])
				}
			}()
		}
		wg.Wait()
		for _, f := range found {
			out = append(out, f...)
		}
	}
	return out[:min(len(out), limit)]
}

// Verify checks everything a vault promises: an unbroken log, every version
// intact under its hash, and files on disk that match the log. It only reads,
// so it is safe next to a running server.
func Verify(root string) (entries int, problems []string) {
	meta := filepath.Join(root, ".daybook")
	heads := map[string]string{}
	seen := map[string]bool{}
	good, size, _, err := Replay(filepath.Join(meta, "log.jsonl"), func(e Entry, _ int64) {
		entries++
		if !e.Side {
			heads[e.Path] = e.Hash
		}
		if e.Hash != "" && !seen[e.Hash] {
			seen[e.Hash] = true
			if data, err := os.ReadFile(filepath.Join(meta, "objects", e.Hash[:2], e.Hash[2:])); err != nil || Sum(data) != e.Hash {
				problems = append(problems, fmt.Sprintf("entry %d %s: version %s is missing or damaged", e.Seq, e.Path, e.Hash[:12]))
			}
		}
	})
	if err != nil {
		problems = append(problems, err.Error())
	}
	if good < size {
		problems = append(problems, "log ends in an incomplete line")
	}
	for path, hash := range heads {
		data, err := os.ReadFile(filepath.Join(root, filepath.FromSlash(path)))
		if (hash == "") != (err != nil) || (hash != "" && Sum(data) != hash) {
			problems = append(problems, path+": file on disk differs from the log (edited since the last scan?)")
		}
	}
	sort.Strings(problems)
	return entries, problems
}
