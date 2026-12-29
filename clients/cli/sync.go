package cli

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"

	"daybook/server/vault"
)

// Syncer mirrors a server's vault in a local folder. All it remembers is, for
// each file, the version it last agreed on with the server. From that and the
// two current versions every case follows:
//
//	only the server changed  -> take the server's version
//	only the folder changed  -> send it
//	both changed             -> send it with the agreed version as base;
//	                            the server merges and returns the result
//	deleted here or there    -> deleted on the other side, unless that side
//	                            was edited: an edit beats a delete
type Syncer struct {
	C    *Client
	Dir  string
	Logf func(format string, args ...any)

	st      state
	known   bool // the state file has been here, so it has to stay
	dirty   bool
	seen    map[string]seen // unchanged files are not read again
	refused map[string]refusal
}

const maxSize = 16 << 20

type seen struct {
	mtime, size int64
	hash        string
}

// refusal is a file the server would not take: tried again when it changes, or after a minute.
type refusal struct {
	was seen
	at  time.Time
}

type state struct {
	Vault string            `json:"vault"`
	Seq   int64             `json:"seq"`
	Mark  string            `json:"mark,omitempty"`
	Files map[string]string `json:"files"`          // path -> hash both sides agreed on
	Late  []vault.Change    `json:"late,omitempty"` // server changes that could not be written yet
}

// ErrFolder means the folder is not the one that was synced before, like a disk that is not mounted.
var ErrFolder = errors.New("the folder or its .daybook is gone: is it mounted? nothing is synced until it is back")

func (s *Syncer) stateFile() string { return filepath.Join(s.Dir, ".daybook", "sync.json") }

func (s *Syncer) logf(format string, args ...any) {
	if s.Logf != nil {
		s.Logf(format, args...)
	}
}

func (s *Syncer) load() error {
	s.st = state{}
	b, err := os.ReadFile(s.stateFile())
	if err == nil {
		err = json.Unmarshal(b, &s.st)
		s.known = true
	} else if errors.Is(err, fs.ErrNotExist) {
		err = nil
	}
	if err == nil && s.st.Files == nil {
		s.st.Files = map[string]string{}
	}
	return err
}

// present refuses to go on when the folder lost what an earlier round left there.
func (s *Syncer) present() error {
	place := s.Dir
	if s.known {
		place = s.stateFile()
	}
	if _, err := os.Stat(place); err != nil {
		return ErrFolder
	}
	return nil
}

func (s *Syncer) save() error {
	if !s.dirty {
		return nil
	}
	if err := s.present(); err != nil {
		return err
	}
	b, _ := json.Marshal(s.st)
	if err := vault.WriteAtomic(s.stateFile(), b); err != nil {
		return err
	}
	s.dirty, s.known = false, true
	return nil
}

func (s *Syncer) set(path, hash string) {
	if hash == "" {
		delete(s.st.Files, path)
	} else {
		s.st.Files[path] = hash
	}
	s.st.Late = slices.DeleteFunc(s.st.Late, func(c vault.Change) bool { return c.Path == path })
	s.dirty = true
}

func (s *Syncer) abs(path string) string { return filepath.Join(s.Dir, filepath.FromSlash(path)) }

// local returns a file's content and hash. Missing files have hash ""; one that cannot be read is an error.
func (s *Syncer) local(path string) ([]byte, string, error) {
	data, err := os.ReadFile(s.abs(path))
	if errors.Is(err, fs.ErrNotExist) || errors.Is(err, syscall.ENOTDIR) {
		return nil, "", nil
	}
	if err != nil {
		return nil, "", err
	}
	return data, vault.Sum(data), nil
}

// write replaces a file, unless it is no longer the version it was judged by.
func (s *Syncer) write(path string, data []byte, over string) (bool, error) {
	if err := s.present(); err != nil {
		return false, err
	}
	moved := false
	err := vault.WriteAtomicIf(s.abs(path), data, func() error {
		if _, now, err := s.local(path); err != nil || now != over {
			moved = true
			return errors.New("changed meanwhile")
		}
		return nil
	})
	if moved {
		return false, nil
	}
	return err == nil, err
}

func (s *Syncer) remove(path string) error {
	if err := os.Remove(s.abs(path)); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	for dir := filepath.Dir(s.abs(path)); dir != filepath.Clean(s.Dir) && os.Remove(dir) == nil; dir = filepath.Dir(dir) {
	}
	return nil
}

// single tells a problem with one file from one that stops everything.
func single(err error) bool {
	var se StatusError
	if errors.Is(err, ErrNotFound) {
		return true
	}
	if !errors.As(err, &se) {
		return false
	}
	switch se.Code {
	case http.StatusUnauthorized, http.StatusForbidden, http.StatusTooManyRequests,
		http.StatusBadGateway, http.StatusServiceUnavailable, http.StatusGatewayTimeout:
		return false
	}
	return true
}

// Sync runs one round: take the server's changes, then send the folder's. It
// reports whether anything moved. wait is how long to listen for server
// changes when there are none yet.
func (s *Syncer) Sync(ctx context.Context, waitSeconds int) (moved bool, err error) {
	if s.st.Files == nil {
		if err := s.load(); err != nil {
			return false, err
		}
	}
	if err := s.present(); err != nil {
		return false, err
	}
	defer func() {
		if serr := s.save(); err == nil {
			err = serr
		}
	}()
	in, err := s.pull(ctx, waitSeconds)
	if err != nil {
		return false, err
	}
	out, err := s.push(ctx)
	return in+out > 0, err
}

// Run syncs until ctx ends, looking at the folder every interval and hearing
// about server changes as they happen.
func (s *Syncer) Run(ctx context.Context, interval time.Duration) error {
	for ctx.Err() == nil {
		if _, err := s.Sync(ctx, int(interval.Seconds())); err != nil && ctx.Err() == nil {
			s.logf("sync: %v", err)
			select {
			case <-time.After(5 * time.Second):
			case <-ctx.Done():
			}
		}
	}
	return nil
}

func (s *Syncer) pull(ctx context.Context, wait int) (n int, err error) {
	cs, err := s.C.Changes(ctx, s.st.Seq, s.st.Mark, wait)
	if err != nil {
		return 0, err
	}
	if s.st.Vault != "" && s.st.Vault != cs.Vault {
		return 0, fmt.Errorf("this folder belongs to vault %s, the server has %s", s.st.Vault, cs.Vault)
	}
	if err := s.present(); err != nil {
		return 0, err
	}
	if cs.Reset {
		// The server went back in time (a restored backup). Forget what was
		// agreed and offer every file again; nothing gets deleted this way.
		s.st.Seq, s.st.Mark, s.st.Files, s.st.Late, s.dirty = 0, "", map[string]string{}, nil, true
		s.seen = nil
		return 1, nil
	}
	newer := map[string]bool{}
	for _, c := range cs.Changes {
		newer[c.Path] = true
	}
	var list, late []vault.Change
	for _, c := range s.st.Late {
		if !newer[c.Path] {
			list = append(list, c)
		}
	}
	for _, c := range append(list, cs.Changes...) {
		// The path comes off the network, and must not lead out of the folder.
		if clean, err := vault.CleanPath(c.Path); err != nil || clean != c.Path {
			s.logf("ignoring %q from the server: not a path in this folder", c.Path)
			continue
		}
		agreed := s.st.Files[c.Path]
		if c.Hash == agreed {
			continue
		}
		_, have, lerr := s.local(c.Path)
		switch {
		case lerr != nil:
			late = append(late, c)
		case have == c.Hash:
			s.set(c.Path, c.Hash)
		case have != agreed && have != "":
			// Edited here too: push sends it and the server sorts it out.
			late = append(late, c)
		case c.Hash == "":
			if err := s.remove(c.Path); err != nil {
				late = append(late, c)
				continue
			}
			s.set(c.Path, "")
			s.logf("deleted %s", c.Path)
			n++
		default:
			data, err := s.C.Object(ctx, c.Hash)
			if err != nil && !single(err) {
				return n, err
			}
			if err != nil {
				s.logf("skipping %s: %v", c.Path, err)
				late = append(late, c)
				continue
			}
			wrote, err := s.write(c.Path, data, have)
			if errors.Is(err, ErrFolder) {
				return n, err
			}
			if !wrote {
				late = append(late, c)
				continue
			}
			s.set(c.Path, c.Hash)
			s.logf("received %s", c.Path)
			n++
		}
	}
	if len(late)+len(s.st.Late) > 0 {
		s.st.Late, s.dirty = late, true
	}
	if s.st.Vault != cs.Vault || s.st.Seq != cs.Seq || s.st.Mark != cs.Mark {
		s.st.Vault, s.st.Seq, s.st.Mark, s.dirty = cs.Vault, cs.Seq, cs.Mark, true
	}
	return n, nil
}

// spelled gives a path the folder names the sync knows, where the disk sees no difference between the two.
func (s *Syncer) spelled(path string, folders map[string]string) string {
	segs := strings.Split(path, "/")
	at := ""
	for i, seg := range segs[:len(segs)-1] {
		if known, ok := folders[strings.ToLower(at+seg)]; ok {
			seg = known[strings.LastIndex(known, "/")+1:]
		}
		segs[i] = seg
		at += seg + "/"
	}
	next := strings.Join(segs, "/")
	if next == path {
		return path
	}
	a, err1 := os.Lstat(s.abs(path))
	b, err2 := os.Lstat(s.abs(next))
	if err1 != nil || err2 != nil || !os.SameFile(a, b) {
		return path
	}
	return next
}

func (s *Syncer) push(ctx context.Context) (n int, err error) {
	folders := map[string]string{"daily": "daily", "book": "book"}
	for path := range s.st.Files {
		for i, r := range path {
			if r == '/' {
				folders[strings.ToLower(path[:i])] = path[:i]
			}
		}
	}
	here := map[string]bool{}
	var paths []string
	whole := true
	filepath.WalkDir(s.Dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			whole = false
			return nil
		}
		if p == s.Dir {
			return nil
		}
		if strings.HasPrefix(d.Name(), ".") {
			if d.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		rel, _ := filepath.Rel(s.Dir, p)
		rel = filepath.ToSlash(rel)
		if clean, err := vault.CleanPath(rel); d.Type().IsRegular() && err == nil {
			// The disk may spell the name differently (macOS); the vault's spelling is NFC.
			clean = s.spelled(clean, folders)
			here[clean] = true
			paths = append(paths, clean)
		}
		return nil
	})
	if s.seen == nil {
		s.seen = map[string]seen{}
	}
	if s.refused == nil {
		s.refused = map[string]refusal{}
	}
	if err := s.present(); err != nil {
		return 0, err
	}
	// A name in the way of another one goes first: note.md for Note.md, or a file for a folder.
	lower := map[string]bool{}
	for path := range here {
		low := strings.ToLower(path)
		lower[low] = true
		for i, r := range low {
			if r == '/' {
				lower[low[:i]] = true
			}
		}
	}
	inTheWay := func(path string) bool {
		low := strings.ToLower(path)
		if lower[low] {
			return true
		}
		for i, r := range low {
			if r == '/' && here[path[:min(i, len(path))]] {
				return true
			}
		}
		return false
	}
	gone := func(blocking bool) error {
		if !whole {
			return nil
		}
		for path, agreed := range s.st.Files {
			if here[path] || inTheWay(path) != blocking {
				continue
			}
			moved, err := s.drop(ctx, path, agreed, blocking)
			if err != nil && !single(err) {
				return err
			}
			if err != nil {
				s.logf("%v", err)
			}
			if moved {
				n++
			}
		}
		return nil
	}
	if err := gone(true); err != nil {
		return n, err
	}
	for _, path := range paths {
		moved, err := s.send(ctx, path)
		if err != nil {
			return n, err
		}
		if moved {
			n++
		}
	}
	if err := gone(false); err != nil {
		return n, err
	}
	if !whole {
		return n, errors.New("part of the folder cannot be read: nothing is deleted until it can")
	}
	return n, nil
}

// send offers one file to the server if it changed. A file the server refuses does not hold up the rest.
func (s *Syncer) send(ctx context.Context, path string) (bool, error) {
	agreed := s.st.Files[path]
	fi, err := os.Lstat(s.abs(path))
	if err != nil {
		return false, nil
	}
	was := seen{fi.ModTime().UnixNano(), fi.Size(), agreed}
	if s.seen[path] == was && time.Since(fi.ModTime()) > 2*time.Second {
		return false, nil
	}
	if r, ok := s.refused[path]; ok && r.was == was && time.Since(r.at) < time.Minute {
		return false, nil
	}
	refuse := func(why string) {
		if r, ok := s.refused[path]; !ok || r.was != was {
			s.logf("not synced %s: %s", path, why)
		}
		s.refused[path] = refusal{was, time.Now()}
	}
	if fi.Size() > maxSize {
		refuse("larger than 16 MB")
		return false, nil
	}
	data, hash, err := s.local(path)
	if err != nil {
		refuse(err.Error())
		return false, nil
	}
	if hash == "" || hash == agreed {
		s.seen[path] = was
		return false, nil
	}
	if err := s.present(); err != nil {
		return false, err
	}
	res, err := s.C.Put(ctx, path, agreed, data)
	if err != nil {
		if !single(err) {
			return false, err
		}
		refuse(err.Error())
		return false, nil
	}
	delete(s.refused, path)
	if !res.Merged {
		s.set(path, res.Hash)
		s.logf("sent %s", path)
		return true, nil
	}
	merged, err := s.content(ctx, res)
	if err != nil {
		return false, err
	}
	wrote, err := s.write(path, merged, hash)
	if err != nil {
		return false, err
	}
	if !wrote {
		// Edited again while the request was out. The server kept what was
		// sent, so the next round merges on top of that.
		s.set(path, res.Sent)
		return true, nil
	}
	s.set(path, res.Hash)
	s.logf("merged %s", path)
	return true, nil
}

// drop deletes a file on the server that is really gone here.
func (s *Syncer) drop(ctx context.Context, path, agreed string, renamed bool) (bool, error) {
	if err := s.present(); err != nil {
		return false, err
	}
	if _, err := os.Lstat(s.abs(path)); !renamed && !errors.Is(err, fs.ErrNotExist) && !errors.Is(err, syscall.ENOTDIR) {
		return false, nil
	}
	res, err := s.C.Delete(ctx, path, agreed)
	if err != nil {
		return false, err
	}
	if res.Hash == "" {
		s.set(path, "")
		s.logf("deleted %s on the server", path)
		return true, nil
	}
	data, err := s.content(ctx, res)
	if err != nil {
		return false, err
	}
	if renamed {
		return s.rejoin(ctx, path, agreed, res.Hash, data)
	}
	if wrote, err := s.write(path, data, ""); err != nil || !wrote {
		return false, err
	}
	s.set(path, res.Hash)
	return true, nil
}

// rejoin puts what others wrote under a note's old name into the note under its new one, which differs only by case.
func (s *Syncer) rejoin(ctx context.Context, path, agreed, hash string, theirs []byte) (bool, error) {
	entries, err := os.ReadDir(filepath.Dir(s.abs(path)))
	if err != nil {
		return false, nil
	}
	for _, e := range entries {
		now := filepath.ToSlash(filepath.Join(filepath.Dir(path), e.Name()))
		if now == path || !strings.EqualFold(now, path) || !e.Type().IsRegular() {
			continue
		}
		mine, have, err := s.local(now)
		if err != nil || !vault.Mergeable(mine) || !vault.Mergeable(theirs) {
			return false, nil
		}
		base, err := s.C.Object(ctx, agreed)
		if err != nil {
			return false, err
		}
		merged, _ := vault.Merge3(string(base), string(theirs), string(mine))
		wrote, err := s.write(now, []byte(merged), have)
		if err != nil || !wrote {
			return false, err
		}
		s.set(path, hash)
		return s.drop(ctx, path, hash, true)
	}
	return false, nil
}

func (s *Syncer) content(ctx context.Context, res vault.Result) ([]byte, error) {
	if res.Content != nil {
		return []byte(*res.Content), nil
	}
	return s.C.Object(ctx, res.Hash)
}
