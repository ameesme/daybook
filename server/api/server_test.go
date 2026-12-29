package api

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"daybook/server/keys"
	"daybook/server/vault"
)

func request(h http.Handler, method, path, from string, header map[string]string) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, path, strings.NewReader("x\n"))
	r.RemoteAddr = from
	for k, v := range header {
		r.Header.Set(k, v)
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w
}

func TestBrowsersAndHomeAssistant(t *testing.T) {
	v, err := vault.Open(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer v.Close()
	reg := &keys.Registry{Dir: v.Meta()}
	h := (&Server{V: v, Keys: reg, Ingress: true}).Handler()
	ha, lan := "172.30.32.2:4000", "192.168.1.20:4000"
	app := map[string]string{"X-Daybook": "1", "X-Remote-User-Name": "Robin B"}

	// Home Assistant has signed its user in; anyone else on the network has to pair.
	if w := request(h, "PUT", "/api/v1/file/a.md?base=", ha, app); w.Code != 200 {
		t.Fatal("ingress request refused", w.Code, w.Body)
	}
	if es, _ := v.History("a.md"); es[0].By != "ha-robin-b" {
		t.Fatal("ingress user not named in the log", es[0].By)
	}
	if w := request(h, "GET", "/api/v1/file/a.md", lan, app); w.Code != 401 {
		t.Fatal("unpaired LAN request let in", w.Code)
	}
	// Another site cannot make the browser write: it cannot set the header.
	if w := request(h, "PUT", "/api/v1/file/a.md?base=", ha, nil); w.Code != 403 {
		t.Fatal("cross-site write let in", w.Code)
	}

	// A browser pairs with a code and gets a cookie that scripts cannot read.
	code, _ := reg.NewCode(1e12, "")
	w := request(h, "POST", "/api/v1/pair", lan, nil)
	if w.Code != 400 {
		t.Fatal("garbage pairing body", w.Code)
	}
	r := httptest.NewRequest("POST", "/api/v1/pair", strings.NewReader(`{"code":"`+code+`","name":"laptop","kind":"web"}`))
	r.RemoteAddr = lan
	w = httptest.NewRecorder()
	h.ServeHTTP(w, r)
	cookie := w.Header().Get("Set-Cookie")
	if w.Code != 200 || !strings.Contains(cookie, "HttpOnly") || !strings.Contains(cookie, "SameSite=Strict") || strings.Contains(w.Body.String(), "dbk_") {
		t.Fatal("pairing a browser", w.Code, cookie, w.Body)
	}
	session := map[string]string{"Cookie": strings.SplitN(cookie, ";", 2)[0], "X-Daybook": "1"}
	if w := request(h, "GET", "/api/v1/file/a.md", lan, session); w.Code != 200 || w.Header().Get("Content-Type") != "text/plain; charset=utf-8" || w.Header().Get("X-Content-Type-Options") != "nosniff" {
		t.Fatal("paired browser", w.Code, w.Header())
	}

	// Wrong codes lock pairing for a while.
	for range 5 {
		request(h, "POST", "/api/v1/pair", lan, nil)
		r := httptest.NewRequest("POST", "/api/v1/pair", strings.NewReader(`{"code":"AAAA-AAAA","name":"x"}`))
		h.ServeHTTP(httptest.NewRecorder(), r)
	}
	r = httptest.NewRequest("POST", "/api/v1/pair", strings.NewReader(`{"code":"AAAA-AAAA","name":"x"}`))
	w = httptest.NewRecorder()
	h.ServeHTTP(w, r)
	if w.Code != 429 {
		t.Fatal("no lockout after wrong codes", w.Code)
	}

	// The web app is served, and locked down.
	if w := request(h, "GET", "/", lan, nil); w.Code != 200 || !strings.Contains(w.Body.String(), "daybook") || !strings.Contains(w.Header().Get("Content-Security-Policy"), "default-src 'self'") {
		t.Fatal("web app", w.Code)
	}
}
