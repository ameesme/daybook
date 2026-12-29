// Package api puts a vault on the network: a handful of HTTP calls that
// every client, from the Mac app to curl, uses the same way.
package api

import (
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"daybook/clients/web"
	"daybook/server/keys"
	"daybook/server/vault"
)

type Server struct {
	V       *vault.Vault
	Keys    *keys.Registry
	Ingress bool // behind Home Assistant ingress, which has already signed the user in
	NoAuth  bool
	Version string

	mu    sync.Mutex
	used  map[string]int64 // signed requests seen, so none can be replayed
	fails []miss           // recent wrong pairing codes
}

type miss struct {
	from string
	at   time.Time
}

type who struct {
	Name, Kind string
	Ambient    bool   // the browser sent the credentials by itself
	Proof      string // the signed request, kept in the log
	bodyHash   string
	jti        string
}

type httpError struct {
	code int
	msg  string
}

func (e httpError) Error() string { return e.msg }

type raw struct {
	data []byte
	hash string
}

func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /api/v1/info", s.api(false, s.info))
	mux.HandleFunc("GET /api/v1/changes", s.api(false, s.changes))
	mux.HandleFunc("GET /api/v1/file/{path...}", s.api(false, s.get))
	mux.HandleFunc("PUT /api/v1/file/{path...}", s.api(true, s.put))
	mux.HandleFunc("DELETE /api/v1/file/{path...}", s.api(true, s.del))
	mux.HandleFunc("POST /api/v1/append/{path...}", s.api(false, s.append))
	mux.HandleFunc("GET /api/v1/object/{hash}", s.api(false, s.object))
	mux.HandleFunc("GET /api/v1/history/{path...}", s.api(false, s.history))
	mux.HandleFunc("GET /api/v1/search", s.api(false, s.search))
	mux.HandleFunc("GET /api/v1/titles", s.api(false, s.titles))
	mux.HandleFunc("GET /api/v1/devices", s.api(true, s.devices))
	mux.HandleFunc("POST /api/v1/devices", s.api(true, s.code))
	mux.HandleFunc("DELETE /api/v1/devices/{name}", s.api(true, s.revoke))
	mux.HandleFunc("POST /api/v1/pair", s.pair)
	mux.HandleFunc("POST /api/v1/logout", s.logout)
	files := http.FileServerFS(web.Files)
	mux.HandleFunc("GET /", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Security-Policy", "default-src 'self'; style-src 'self' 'unsafe-inline'; frame-ancestors 'self'")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Cache-Control", "no-cache")
		files.ServeHTTP(w, r)
	})
	return mux
}

func fail(w http.ResponseWriter, err error) {
	code := http.StatusInternalServerError
	var he httpError
	switch {
	case errors.As(err, &he):
		code = he.code
	case errors.Is(err, vault.ErrNotFound):
		code = http.StatusNotFound
	case errors.Is(err, vault.ErrTooLarge):
		code = http.StatusRequestEntityTooLarge
	case errors.Is(err, vault.ErrExists):
		code = http.StatusConflict
	case errors.Is(err, vault.ErrBusy):
		code = http.StatusConflict
	case errors.Is(err, vault.ErrPath):
		code = http.StatusBadRequest
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(map[string]string{"error": err.Error()})
}

// api wraps a handler with everything the calls share: read the body, find
// out who is asking, check they may, and write the answer.
func (s *Server) api(full bool, fn func(r *http.Request, id *who, body []byte) (any, error)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		// Who asks is clear from the headers, so a stranger's body is never read.
		id, err := s.identify(r)
		if err != nil {
			fail(w, httpError{http.StatusUnauthorized, err.Error()})
			return
		}
		var body []byte
		if r.Method != http.MethodGet {
			rc := http.NewResponseController(w)
			rc.SetReadDeadline(time.Now().Add(2 * time.Minute))
			body, err = io.ReadAll(http.MaxBytesReader(w, r.Body, s.V.MaxSize+1))
			var big *http.MaxBytesError
			if errors.As(err, &big) {
				fail(w, vault.ErrTooLarge)
				return
			}
			if err != nil {
				fail(w, httpError{http.StatusBadRequest, "the request was cut short"})
				return
			}
			rc.SetReadDeadline(time.Time{})
		}
		if id.Proof != "" {
			if err := s.spend(r, id, body); err != nil {
				fail(w, httpError{http.StatusUnauthorized, err.Error()})
				return
			}
		}
		// A page on another site can make a browser send cookies, but not this header.
		if id.Ambient && r.Method != http.MethodGet && r.Header.Get("X-Daybook") == "" {
			fail(w, httpError{http.StatusForbidden, "missing X-Daybook header"})
			return
		}
		if full && id.Kind == "agent" {
			fail(w, httpError{http.StatusForbidden, "agents can read, and append to their own daily file"})
			return
		}
		out, err := fn(r, id, body)
		if err != nil {
			fail(w, err)
			return
		}
		w.Header().Set("X-Content-Type-Options", "nosniff")
		switch o := out.(type) {
		case nil:
			w.WriteHeader(http.StatusNoContent)
		case raw:
			// Vault content is never served as anything a browser would run.
			ct := "application/octet-stream"
			if vault.Mergeable(o.data) {
				ct = "text/plain; charset=utf-8"
			}
			w.Header().Set("Content-Type", ct)
			w.Header().Set("X-Daybook-Hash", o.hash)
			w.Write(o.data)
		default:
			w.Header().Set("Content-Type", "application/json")
			json.NewEncoder(w).Encode(o)
		}
	}
}

func (s *Server) identify(r *http.Request) (*who, error) {
	if s.NoAuth {
		// Everyone who can reach the port may write, but not a website that is open in their browser.
		if o := r.Header.Get("Origin"); o != "" && !strings.HasSuffix(o, "://"+r.Host) {
			return nil, errors.New("request from another site")
		}
		return &who{Name: "local", Kind: "device"}, nil
	}
	if host, _, _ := net.SplitHostPort(r.RemoteAddr); s.Ingress && host == "172.30.32.2" {
		name := strings.Trim(regexp.MustCompile(`[^a-z0-9]+`).ReplaceAllString(strings.ToLower(r.Header.Get("X-Remote-User-Name")), "-"), "-")
		if name == "" {
			name = "user"
		}
		return &who{Name: "ha-" + name, Kind: "web", Ambient: true}, nil
	}
	if tok, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer "); ok {
		if strings.Count(tok, ".") == 2 {
			return s.signed(r, tok)
		}
		if d := s.Keys.ByToken(tok); d != nil {
			return &who{Name: d.Name, Kind: d.Kind}, nil
		}
		return nil, errors.New("unknown token")
	}
	if c, err := r.Cookie("daybook"); err == nil {
		if d := s.Keys.ByToken(c.Value); d != nil {
			return &who{Name: d.Name, Kind: d.Kind, Ambient: true}, nil
		}
	}
	return nil, errors.New("not paired")
}

// signed accepts a request signed by a paired device's key: fresh, made for
// exactly this method and path. spend checks the rest once the body is in.
func (s *Server) signed(r *http.Request, tok string) (*who, error) {
	var dev *keys.Device
	c, err := keys.Verify(tok, func(name string) ed25519.PublicKey {
		dev = s.Keys.ByName(name)
		return dev.PublicKey()
	})
	if err != nil {
		return nil, err
	}
	now := time.Now().Unix()
	if d := now - c.Iat; d > 300 || d < -300 {
		return nil, fmt.Errorf("request is not fresh: device clock is %d s off the server's", -d)
	}
	htp := r.URL.Path
	if r.URL.RawQuery != "" {
		htp += "?" + r.URL.RawQuery
	}
	if c.Htm != r.Method || c.Htp != htp {
		return nil, errors.New("signature is for a different request")
	}
	return &who{Name: dev.Name, Kind: dev.Kind, Proof: tok, bodyHash: c.Bh, jti: c.Jti}, nil
}

// spend holds the body against the signature and makes sure the request never works again.
func (s *Server) spend(r *http.Request, id *who, body []byte) error {
	if sum := sha256.Sum256(body); id.bodyHash != hex.EncodeToString(sum[:]) {
		return errors.New("signature is for a different request")
	}
	if r.Method == http.MethodGet {
		return nil
	}
	now := time.Now().Unix()
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.used == nil {
		s.used = map[string]int64{}
	}
	for k, exp := range s.used {
		if exp < now {
			delete(s.used, k)
		}
	}
	if _, seen := s.used[id.Name+"/"+id.jti]; seen || id.jti == "" {
		return errors.New("request was already used")
	}
	s.used[id.Name+"/"+id.jti] = now + 600
	return nil
}

// path reads the file path from the URL. "@today" stands for the server's
// current day folder and "@me" for the caller's name, so an agent can write
// to daily/@today/@me.md without knowing the date.
func (s *Server) path(r *http.Request, id *who) string {
	segs := strings.Split(r.PathValue("path"), "/")
	for i, seg := range segs {
		if seg == "@today" {
			segs[i] = strings.TrimPrefix(vault.DayDir(s.V.Today()), "daily/")
		} else if rest, ok := strings.CutPrefix(seg, "@me."); ok {
			segs[i] = id.Name + "." + rest
		}
	}
	return strings.Join(segs, "/")
}

func (s *Server) info(r *http.Request, id *who, _ []byte) (any, error) {
	return map[string]any{
		"name": "daybook", "version": s.Version, "vault": s.V.ID,
		"today": s.V.Today().Format("2006-01-02"), "you": id.Name, "kind": id.Kind,
	}, nil
}

func (s *Server) changes(r *http.Request, _ *who, _ []byte) (any, error) {
	since, _ := strconv.ParseInt(r.URL.Query().Get("since"), 10, 64)
	wait, _ := strconv.Atoi(r.URL.Query().Get("wait"))
	seq, mark, list, reset := s.V.Changes(r.Context(), since, r.URL.Query().Get("mark"), time.Duration(min(max(wait, 0), 50))*time.Second)
	if list == nil {
		list = []vault.Change{}
	}
	return map[string]any{"vault": s.V.ID, "seq": seq, "mark": mark, "reset": reset, "changes": list}, nil
}

func (s *Server) get(r *http.Request, id *who, _ []byte) (any, error) {
	data, head, err := s.V.Read(s.path(r, id))
	return raw{data, head.Hash}, err
}

func (s *Server) put(r *http.Request, id *who, body []byte) (any, error) {
	return s.V.Put(s.path(r, id), r.URL.Query().Get("base"), body, id.Name, id.Proof)
}

func (s *Server) del(r *http.Request, id *who, _ []byte) (any, error) {
	return s.V.Delete(s.path(r, id), r.URL.Query().Get("base"), id.Name, id.Proof)
}

var agentFile = regexp.MustCompile(`^daily/\d{4}/(\d{4}-\d\d-\d\d)/([^/]+)\.md$`)

func (s *Server) append(r *http.Request, id *who, body []byte) (any, error) {
	path := s.path(r, id)
	// A day of slack, for an agent that writes around midnight or in another time zone.
	near := func(day string) bool {
		t := s.V.Today()
		return day >= t.AddDate(0, 0, -1).Format("2006-01-02") && day <= t.AddDate(0, 0, 1).Format("2006-01-02")
	}
	if m := agentFile.FindStringSubmatch(path); id.Kind == "agent" && (m == nil || m[2] != id.Name || !near(m[1])) {
		return nil, httpError{http.StatusForbidden, "an agent appends only to its own file: daily/@today/@me.md"}
	}
	if r.URL.Query().Get("stamp") != "" {
		body = append([]byte("- "+s.V.Today().Format("15:04")+" "), body...)
	}
	return s.V.Append(path, body, id.Name, id.Proof)
}

func (s *Server) object(r *http.Request, _ *who, _ []byte) (any, error) {
	data, err := s.V.Object(r.PathValue("hash"))
	return raw{data, r.PathValue("hash")}, err
}

func (s *Server) history(r *http.Request, id *who, _ []byte) (any, error) {
	path, err := vault.CleanPath(s.path(r, id))
	if err != nil {
		return nil, err
	}
	return s.V.History(path)
}

func (s *Server) search(r *http.Request, _ *who, _ []byte) (any, error) {
	q := r.URL.Query()
	if q.Get("q") == "" {
		return []vault.Match{}, nil
	}
	out := s.V.Search(q.Get("q"), q.Get("prefix"), 100)
	if out == nil {
		out = []vault.Match{}
	}
	return out, nil
}

func (s *Server) titles(*http.Request, *who, []byte) (any, error) { return s.V.Titles(), nil }

func (s *Server) devices(r *http.Request, _ *who, _ []byte) (any, error) {
	list := []keys.Device{}
	for _, d := range s.Keys.List() {
		if !d.Removed {
			d.Token, d.Key = "", ""
			list = append(list, d)
		}
	}
	return list, nil
}

func (s *Server) code(r *http.Request, _ *who, _ []byte) (any, error) {
	code, err := s.Keys.NewCode(15*time.Minute, "")
	return map[string]any{"code": code, "minutes": 15}, err
}

func (s *Server) revoke(r *http.Request, _ *who, _ []byte) (any, error) {
	return nil, s.Keys.Revoke(r.PathValue("name"))
}

// pair turns a one-time code into a paired device. A device sends its public
// key; a browser sends none and gets a session cookie.
func (s *Server) pair(w http.ResponseWriter, r *http.Request) {
	var req struct{ Code, Name, Kind, Key string }
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&req); err != nil {
		fail(w, httpError{http.StatusBadRequest, "expected JSON"})
		return
	}
	from, _, _ := net.SplitHostPort(r.RemoteAddr)
	s.mu.Lock()
	recent, mine := s.fails[:0], 0
	for _, f := range s.fails {
		if time.Since(f.at) < time.Minute {
			recent = append(recent, f)
			if f.from == from {
				mine++
			}
		}
	}
	s.fails = recent
	blocked := mine >= 5 || len(recent) >= 100
	s.mu.Unlock()
	if blocked {
		fail(w, httpError{http.StatusTooManyRequests, "too many wrong codes, wait a minute"})
		return
	}
	d := keys.Device{Name: req.Name, Kind: req.Kind, Key: req.Key}
	if d.Kind == "" {
		d.Kind = "device"
	}
	if d.Kind != "device" && d.Kind != "agent" && d.Kind != "web" {
		fail(w, httpError{http.StatusBadRequest, "kind must be device, agent or web"})
		return
	}
	var token string
	if d.Key == "" {
		token, d.Token = keys.NewToken()
	} else if k, err := keys.Decode(d.Key); err != nil || len(k) != ed25519.PublicKeySize {
		fail(w, httpError{http.StatusBadRequest, "key must be a base64url Ed25519 public key"})
		return
	}
	if err := s.Keys.Pair(req.Code, d); errors.Is(err, keys.ErrCode) {
		s.mu.Lock()
		s.fails = append(s.fails, miss{from, time.Now()})
		s.mu.Unlock()
		fail(w, httpError{http.StatusForbidden, err.Error()})
		return
	} else if err != nil {
		fail(w, httpError{http.StatusConflict, err.Error()})
		return
	}
	if d.Kind == "web" {
		http.SetCookie(w, &http.Cookie{Name: "daybook", Value: token, Path: "/", HttpOnly: true,
			SameSite: http.SameSiteStrictMode, Secure: r.TLS != nil, MaxAge: 400 * 24 * 3600})
		token = ""
	}
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(map[string]string{"name": d.Name, "vault": s.V.ID, "token": token})
}

func (s *Server) logout(w http.ResponseWriter, r *http.Request) {
	if c, err := r.Cookie("daybook"); err == nil && r.Header.Get("X-Daybook") != "" {
		if d := s.Keys.ByToken(c.Value); d != nil {
			s.Keys.Revoke(d.Name)
		}
	}
	http.SetCookie(w, &http.Cookie{Name: "daybook", Path: "/", MaxAge: -1})
	w.WriteHeader(http.StatusNoContent)
}
