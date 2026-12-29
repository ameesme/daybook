// Package cli talks to a daybook server and keeps a folder in sync with it.
// It is the reference for every other client: the rules in sync.go are all
// there is to the protocol.
package cli

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"

	"daybook/server/keys"
	"daybook/server/vault"
)

type Client struct {
	URL   string             // https://host:port
	Name  string             // device name
	Key   ed25519.PrivateKey // signs requests; or
	Token string             // a session token
	HTTP  *http.Client
}

type ChangeSet struct {
	Vault   string         `json:"vault"`
	Seq     int64          `json:"seq"`
	Reset   bool           `json:"reset"`
	Mark    string         `json:"mark"` // the log line at Seq, to tell a restored server from the one it was
	Changes []vault.Change `json:"changes"`
}

var ErrNotFound = errors.New("not found")

// StatusError is an answer from the server that is not a yes.
type StatusError struct {
	Code int
	Msg  string
}

func (e StatusError) Error() string { return e.Msg }

// do sends one request. path is the part after /api/v1/, unescaped.
func (c *Client) do(ctx context.Context, method, path string, q url.Values, body []byte) ([]byte, http.Header, error) {
	segs := strings.Split(path, "/")
	for i, s := range segs {
		segs[i] = url.PathEscape(s)
	}
	u, htp := strings.TrimRight(c.URL, "/")+"/api/v1/"+strings.Join(segs, "/"), "/api/v1/"+path
	if len(q) > 0 {
		u, htp = u+"?"+q.Encode(), htp+"?"+q.Encode()
	}
	req, err := http.NewRequestWithContext(ctx, method, u, bytes.NewReader(body))
	if err != nil {
		return nil, nil, err
	}
	if c.Key != nil {
		req.Header.Set("Authorization", "Bearer "+keys.Sign(c.Name, c.Key, method, htp, body))
	} else if c.Token != "" {
		req.Header.Set("Authorization", "Bearer "+c.Token)
	}
	hc := c.HTTP
	if hc == nil {
		hc = http.DefaultClient
	}
	res, err := hc.Do(req)
	if err != nil {
		return nil, nil, err
	}
	defer res.Body.Close()
	data, err := io.ReadAll(res.Body)
	if err != nil {
		return nil, nil, err
	}
	if res.StatusCode == http.StatusNotFound {
		return nil, nil, ErrNotFound
	}
	if res.StatusCode >= 300 {
		var e struct{ Error string }
		json.Unmarshal(data, &e)
		return nil, nil, StatusError{res.StatusCode, fmt.Sprintf("%s %s: %s (%d)", method, path, e.Error, res.StatusCode)}
	}
	return data, res.Header, nil
}

func (c *Client) json(ctx context.Context, method, path string, q url.Values, body []byte, out any) error {
	data, _, err := c.do(ctx, method, path, q, body)
	if err != nil || out == nil || len(data) == 0 {
		return err
	}
	return json.Unmarshal(data, out)
}

func (c *Client) Changes(ctx context.Context, since int64, mark string, waitSeconds int) (cs ChangeSet, err error) {
	q := url.Values{"since": {strconv.FormatInt(since, 10)}, "wait": {strconv.Itoa(waitSeconds)}}
	if mark != "" {
		q.Set("mark", mark)
	}
	return cs, c.json(ctx, "GET", "changes", q, nil, &cs)
}

func (c *Client) Get(ctx context.Context, path string) (data []byte, hash string, err error) {
	data, h, err := c.do(ctx, "GET", "file/"+path, nil, nil)
	if err != nil {
		return nil, "", err
	}
	return data, h.Get("X-Daybook-Hash"), nil
}

func (c *Client) Object(ctx context.Context, hash string) ([]byte, error) {
	data, _, err := c.do(ctx, "GET", "object/"+hash, nil, nil)
	if err == nil && vault.Sum(data) != hash {
		return nil, StatusError{http.StatusUnprocessableEntity, "version " + hash + " arrived damaged"}
	}
	return data, err
}

func (c *Client) Put(ctx context.Context, path, base string, data []byte) (r vault.Result, err error) {
	return r, c.json(ctx, "PUT", "file/"+path, url.Values{"base": {base}}, data, &r)
}

func (c *Client) Delete(ctx context.Context, path, base string) (r vault.Result, err error) {
	return r, c.json(ctx, "DELETE", "file/"+path, url.Values{"base": {base}}, nil, &r)
}

func (c *Client) Append(ctx context.Context, path string, text []byte, stamp bool) (r vault.Result, err error) {
	q := url.Values{}
	if stamp {
		q.Set("stamp", "1")
	}
	return r, c.json(ctx, "POST", "append/"+path, q, text, &r)
}

func (c *Client) History(ctx context.Context, path string) (es []vault.Entry, err error) {
	return es, c.json(ctx, "GET", "history/"+path, nil, nil, &es)
}

// Pair trades a pairing code for a place in the server's device list. With a
// public key the device signs its requests from then on; without one the
// server returns a token.
func (c *Client) Pair(ctx context.Context, code, name, kind string, pub ed25519.PublicKey) (token string, err error) {
	req := map[string]string{"code": code, "name": name, "kind": kind}
	if pub != nil {
		req["key"] = keys.Encode(pub)
	}
	body, _ := json.Marshal(req)
	var out struct{ Token string }
	err = c.json(ctx, "POST", "pair", nil, body, &out)
	return out.Token, err
}
