// Package keys is how devices prove who they are.
//
// A device owns an Ed25519 key and signs every request as a short-lived JWT
// (RFC 7519, EdDSA per RFC 8037) that names the method, path and body hash.
// Nothing secret crosses the wire, and the signed request doubles as proof of
// who made a change. A browser cannot hold a key on plain HTTP, so it gets a
// random session token in a cookie instead.
package keys

import (
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"

	"daybook/server/vault"
)

var b64 = base64.RawURLEncoding

type Device struct {
	Name    string `json:"name"`
	Kind    string `json:"kind"`            // device: full access. agent: read, and append to its own daily file. web: a browser.
	Key     string `json:"key,omitempty"`   // Ed25519 public key
	Token   string `json:"token,omitempty"` // SHA-256 of a session token
	Created string `json:"created"`
	Revoked bool   `json:"revoked,omitempty"`
	Removed bool   `json:"removed,omitempty"` // off the list; the record stays so the name is never handed out again
}

// Registry is the list of paired devices, kept in .daybook/devices.json.
type Registry struct {
	Dir string
	mu  sync.Mutex
}

var nameRE = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,31}$`)

func (r *Registry) file() string { return filepath.Join(r.Dir, "devices.json") }

func (r *Registry) List() []Device {
	ds, _ := r.read()
	return ds
}

func (r *Registry) read() (ds []Device, err error) {
	b, err := os.ReadFile(r.file())
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err == nil {
		err = json.Unmarshal(b, &ds)
	}
	if err != nil {
		return nil, fmt.Errorf("the list of devices cannot be read: %w", err)
	}
	return ds, nil
}

// hold keeps the server and the command line from changing the list at the same time.
func (r *Registry) hold() (func(), error) {
	r.mu.Lock()
	for range 100 {
		if f, err := vault.Lock(filepath.Join(r.Dir, "devices.lock")); err == nil {
			return func() { f.Close(); r.mu.Unlock() }, nil
		}
		time.Sleep(50 * time.Millisecond)
	}
	r.mu.Unlock()
	return nil, errors.New("the list of devices is in use")
}

func (r *Registry) save(ds []Device) error {
	b, _ := json.MarshalIndent(ds, "", "  ")
	return vault.WritePrivate(r.file(), append(b, '\n'))
}

// ErrCode is a wrong, used or expired pairing code.
var ErrCode = errors.New("wrong or expired pairing code")

// Pair registers a device in exchange for a pairing code. The code is only
// spent when the device was added. Names are never reused, so the log stays
// unambiguous.
func (r *Registry) Pair(code string, d Device) error {
	free, err := r.hold()
	if err != nil {
		return err
	}
	defer free()
	code = cleanCode(code)
	file := filepath.Join(r.Dir, "codes", code)
	b, err := os.ReadFile(file)
	exp, kind, _ := strings.Cut(string(b), " ")
	if until, perr := time.Parse(time.RFC3339, exp); code == "" || err != nil || perr != nil || time.Now().After(until) {
		return ErrCode
	}
	if kind != "" && d.Kind != kind {
		return fmt.Errorf("this code only pairs a device of kind %s", kind)
	}
	if !nameRE.MatchString(d.Name) || d.Name == "fs" || d.Name == "daybook" || d.Name == "note" || d.Name == "local" || strings.HasPrefix(d.Name, "ha-") {
		return errors.New("name must be lowercase letters, digits and dashes, and not a reserved word")
	}
	ds, err := r.read()
	if err != nil {
		return err
	}
	for _, o := range ds {
		if o.Name == d.Name {
			return fmt.Errorf("the name %q is taken", d.Name)
		}
	}
	d.Created = time.Now().UTC().Format(time.RFC3339)
	if err := r.save(append(ds, d)); err != nil {
		return err
	}
	return os.Remove(file)
}

// Revoke unpairs a device. Asked again for one that is already unpaired, it takes it off the list.
func (r *Registry) Revoke(name string) error {
	free, err := r.hold()
	if err != nil {
		return err
	}
	defer free()
	ds, err := r.read()
	if err != nil {
		return err
	}
	for i := range ds {
		if ds[i].Name == name {
			ds[i].Removed = ds[i].Revoked
			ds[i].Revoked = true
			return r.save(ds)
		}
	}
	return errors.New("no such device")
}

func (r *Registry) find(match func(Device) bool) *Device {
	for _, d := range r.List() {
		if !d.Revoked && match(d) {
			return &d
		}
	}
	return nil
}

func (r *Registry) ByName(name string) *Device {
	return r.find(func(d Device) bool { return d.Name == name })
}

func (r *Registry) ByToken(token string) *Device {
	h := hashToken(token)
	return r.find(func(d Device) bool { return d.Token != "" && d.Token == h })
}

func hashToken(t string) string {
	s := sha256.Sum256([]byte(t))
	return hex.EncodeToString(s[:])
}

// NewToken makes a session token and the hash to store for it.
func NewToken() (token, hash string) {
	b := make([]byte, 32)
	rand.Read(b)
	token = "dbk_" + b64.EncodeToString(b)
	return token, hashToken(token)
}

// Pairing codes are files in .daybook/codes, so any process with access to
// the vault folder can hand one out. Each works once.

const alphabet = "ABCDEFGHJKMNPQRSTVWXYZ23456789"

func cleanCode(c string) string {
	c = strings.ToUpper(strings.NewReplacer("-", "", " ", "").Replace(c))
	if len(c) != 8 || strings.Trim(c, alphabet) != "" {
		return ""
	}
	return c
}

// NewCode makes a pairing code. With a kind it pairs nothing else, so an agent cannot call itself a device.
func (r *Registry) NewCode(ttl time.Duration, kind string) (string, error) {
	b := make([]byte, 8)
	rand.Read(b)
	for i := range b {
		b[i] = alphabet[int(b[i])%len(alphabet)]
	}
	dir := filepath.Join(r.Dir, "codes")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return "", err
	}
	exp := time.Now().Add(ttl).UTC().Format(time.RFC3339)
	if err := os.WriteFile(filepath.Join(dir, string(b)), []byte(strings.TrimSpace(exp+" "+kind)), 0o600); err != nil {
		return "", err
	}
	return string(b[:4]) + "-" + string(b[4:]), nil
}

// Claims is the payload of a signed request.
type Claims struct {
	Iss string `json:"iss"` // device name
	Iat int64  `json:"iat"`
	Exp int64  `json:"exp"`
	Jti string `json:"jti"`
	Htm string `json:"htm"`          // method
	Htp string `json:"htp"`          // path and query, from /api/ on
	Bh  string `json:"bh,omitempty"` // SHA-256 of the body
}

const header = `{"alg":"EdDSA","typ":"JWT"}`

// Sign makes the Authorization value for one request.
func Sign(name string, key ed25519.PrivateKey, method, htp string, body []byte) string {
	jti := make([]byte, 12)
	rand.Read(jti)
	now := time.Now().Unix()
	sum := sha256.Sum256(body)
	c, _ := json.Marshal(Claims{name, now, now + 60, b64.EncodeToString(jti), method, htp, hex.EncodeToString(sum[:])})
	msg := b64.EncodeToString([]byte(header)) + "." + b64.EncodeToString(c)
	return msg + "." + b64.EncodeToString(ed25519.Sign(key, []byte(msg)))
}

// Verify checks the signature of a signed request against the key that pub
// returns for its device. It does not judge time, method, path or body: the
// server does that for live requests, and old proofs in the log stay valid.
func Verify(jwt string, pub func(name string) ed25519.PublicKey) (Claims, error) {
	var c Claims
	parts := strings.Split(jwt, ".")
	if len(parts) != 3 {
		return c, errors.New("not a signed request")
	}
	var h struct{ Alg string }
	hb, _ := b64.DecodeString(parts[0])
	if json.Unmarshal(hb, &h) != nil || h.Alg != "EdDSA" {
		return c, errors.New("unsupported signature algorithm")
	}
	cb, err1 := b64.DecodeString(parts[1])
	sig, err2 := b64.DecodeString(parts[2])
	if err1 != nil || err2 != nil || json.Unmarshal(cb, &c) != nil {
		return c, errors.New("malformed signed request")
	}
	key := pub(c.Iss)
	if len(key) != ed25519.PublicKeySize || !ed25519.Verify(key, []byte(parts[0]+"."+parts[1]), sig) {
		return c, errors.New("bad signature")
	}
	return c, nil
}

// PublicKey decodes a device's stored key.
func (d *Device) PublicKey() ed25519.PublicKey {
	if d == nil {
		return nil
	}
	k, _ := b64.DecodeString(d.Key)
	return k
}

func Encode(b []byte) string          { return b64.EncodeToString(b) }
func Decode(s string) ([]byte, error) { return b64.DecodeString(s) }
