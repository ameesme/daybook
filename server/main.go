// daybook is one program: the server that keeps a vault, and the small tools
// that talk to it.
package main

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
	"time"
	_ "time/tzdata"

	"daybook/clients/cli"
	"daybook/server/api"
	"daybook/server/keys"
	"daybook/server/vault"
)

const version = "1.0.1"

const usage = `daybook ` + version + ` - daily notes as plain files, synced

On the machine that keeps the notes:
  daybook serve [--dir DIR] [--listen :8750]    run the server and web app
  daybook code [--agent] [--dir DIR]            print a code to pair a device, or only an agent
  daybook devices [--dir DIR]                   list paired devices
  daybook revoke NAME [--dir DIR]               unpair a device
  daybook verify [--dir DIR]                    check the log, versions and proofs

Anywhere else:
  daybook pair URL CODE NAME [--agent]          pair this machine
  daybook sync DIR                              keep a folder in sync
  daybook log TEXT                              add a line to your daily file (agents)
  daybook cat PATH                              print a file, e.g. daily/@today/note.md
  daybook put PATH < file                       write a file
  daybook ls [PREFIX]                           list files
  daybook history PATH                          list the versions of a file

DIR defaults to $DAYBOOK_DIR, then ./notes.`

func main() {
	log.SetFlags(0)
	if len(os.Args) < 2 {
		fmt.Println(usage)
		return
	}
	cmd, args := os.Args[1], os.Args[2:]
	fs := flag.NewFlagSet(cmd, flag.ExitOnError)
	dir := fs.String("dir", envOr("DAYBOOK_DIR", "notes"), "vault folder")
	agent := fs.Bool("agent", false, "pair as an agent: read everything, append to its own daily file")
	listen := fs.String("listen", envOr("DAYBOOK_LISTEN", ":8750"), "address to listen on")
	tz := fs.String("tz", os.Getenv("TZ"), "time zone that decides what today is")
	ha := fs.Bool("ha", false, "run as a Home Assistant app")
	noAuth := fs.Bool("no-auth", false, "trust everyone who can reach the port")
	cert := fs.String("tls-cert", "", "TLS certificate file")
	key := fs.String("tls-key", "", "TLS key file")
	// Flags may come before or after the other arguments.
	var rest []string
	if cmd == "log" {
		rest, args = args, nil
	}
	for len(args) > 0 {
		fs.Parse(args)
		if args = fs.Args(); len(args) > 0 {
			rest, args = append(rest, args[0]), args[1:]
		}
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	var err error
	switch cmd {
	case "serve":
		err = serve(ctx, *dir, *listen, *tz, *ha, *noAuth, *cert, *key)
	case "code":
		var code string
		kind := ""
		if *agent {
			kind = "agent"
		}
		if code, err = registry(*dir).NewCode(15*time.Minute, kind); err == nil {
			fmt.Println(code)
		}
	case "devices":
		for _, d := range registry(*dir).List() {
			state := ""
			if d.Revoked {
				state = "revoked"
			}
			if d.Removed {
				state = "removed"
			}
			fmt.Printf("%-24s %-7s %s %s\n", d.Name, d.Kind, d.Created, state)
		}
	case "revoke":
		need(rest, 1)
		err = registry(*dir).Revoke(rest[0])
	case "verify":
		err = verify(*dir)
	case "pair":
		need(rest, 3)
		err = pair(ctx, rest[0], rest[1], rest[2], *agent)
	case "sync":
		need(rest, 1)
		s := &cli.Syncer{C: load(), Dir: rest[0], Logf: log.Printf}
		if err = os.MkdirAll(rest[0], 0o755); err == nil {
			err = s.Run(ctx, 2*time.Second)
		}
	case "log":
		text := []byte(strings.Join(rest, " "))
		if len(rest) == 0 {
			text, _ = io.ReadAll(os.Stdin)
		}
		_, err = load().Append(ctx, "daily/@today/@me.md", text, true)
	case "cat":
		need(rest, 1)
		var data []byte
		if data, _, err = load().Get(ctx, rest[0]); err == nil {
			os.Stdout.Write(data)
		}
	case "put":
		need(rest, 1)
		c := load()
		data, _ := io.ReadAll(os.Stdin)
		_, base, gerr := c.Get(ctx, rest[0])
		if gerr != nil && !errors.Is(gerr, cli.ErrNotFound) {
			err = gerr
			break
		}
		_, err = c.Put(ctx, rest[0], base, data)
	case "ls":
		var cs cli.ChangeSet
		if cs, err = load().Changes(ctx, 0, "", 0); err == nil {
			sort.Slice(cs.Changes, func(i, j int) bool { return cs.Changes[i].Path < cs.Changes[j].Path })
			for _, c := range cs.Changes {
				if len(rest) == 0 || strings.HasPrefix(c.Path, rest[0]) {
					fmt.Println(c.Path)
				}
			}
		}
	case "history":
		need(rest, 1)
		var es []vault.Entry
		if es, err = load().History(ctx, rest[0]); err == nil {
			for _, e := range es {
				hash := "deleted"
				if e.Hash != "" {
					hash = e.Hash[:12]
				}
				fmt.Printf("%s  %-12s %-16s %-6s %6d  %s\n", e.Time, hash, e.By, e.Via, e.Size, e.Flag)
			}
		}
	default:
		fmt.Println(usage)
		os.Exit(2)
	}
	if err != nil && ctx.Err() == nil {
		log.Fatalf("daybook: %v", err)
	}
}

func envOr(name, fallback string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return fallback
}

func need(args []string, n int) {
	if len(args) != n {
		fmt.Println(usage)
		os.Exit(2)
	}
}

func registry(dir string) *keys.Registry {
	return &keys.Registry{Dir: filepath.Join(dir, ".daybook")}
}

func serve(ctx context.Context, dir, listen, tz string, ha, noAuth bool, cert, key string) error {
	if ha {
		// Home Assistant hands an app its settings as JSON.
		var opt struct{ Vault, Timezone string }
		if b, err := os.ReadFile("/data/options.json"); err == nil {
			json.Unmarshal(b, &opt)
		}
		dir, listen = envOr("DAYBOOK_DIR", "/share/daybook"), ":8750"
		if opt.Vault != "" {
			dir = opt.Vault
		}
		if opt.Timezone != "" {
			tz = opt.Timezone
		}
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	v, err := vault.Open(dir)
	if err != nil {
		return err
	}
	defer v.Close()
	v.Logf = log.Printf
	if tz != "" {
		if v.Loc, err = time.LoadLocation(tz); err != nil {
			return err
		}
	}
	if err := v.Scan(); err != nil {
		return err
	}
	reg := registry(dir)
	srv := &api.Server{V: v, Keys: reg, Ingress: ha, NoAuth: noAuth, Version: version}
	log.Printf("daybook %s, vault %s, listening on %s", version, v.Root, listen)
	if !noAuth && len(reg.List()) == 0 {
		if code, err := reg.NewCode(time.Hour, ""); err == nil {
			log.Printf("no devices yet. pair the first one within the hour with code %s", code)
		}
	}
	// Anything may write into the folder, so look every two seconds; less often
	// when a look takes long, up to half a minute.
	go func() {
		wait := 2 * time.Second
		for {
			select {
			case <-ctx.Done():
				return
			case <-time.After(wait):
			}
			start := time.Now()
			if err := v.Scan(); err != nil {
				log.Printf("scan: %v", err)
			}
			wait = min(max(2*time.Second, 100*time.Since(start)), 30*time.Second)
		}
	}()
	hs := &http.Server{Addr: listen, Handler: srv.Handler(), ReadHeaderTimeout: 10 * time.Second,
		BaseContext: func(net.Listener) context.Context { return ctx }}
	go func() {
		<-ctx.Done()
		sctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		hs.Shutdown(sctx)
	}()
	if cert != "" {
		err = hs.ListenAndServeTLS(cert, key)
	} else {
		err = hs.ListenAndServe()
	}
	if errors.Is(err, http.ErrServerClosed) {
		return nil
	}
	return err
}

// The client side keeps its server address and key in one small file.

type config struct {
	URL   string `json:"url"`
	Name  string `json:"name"`
	Key   string `json:"key,omitempty"` // Ed25519 seed
	Token string `json:"token,omitempty"`
}

func configFile() string {
	if p := os.Getenv("DAYBOOK_CONFIG"); p != "" {
		return p
	}
	d, _ := os.UserConfigDir()
	return filepath.Join(d, "daybook", "config.json")
}

func load() *cli.Client {
	var c config
	if b, err := os.ReadFile(configFile()); err == nil {
		json.Unmarshal(b, &c)
	}
	// A container can skip the file and pass these instead.
	c.URL, c.Token = envOr("DAYBOOK_URL", c.URL), envOr("DAYBOOK_TOKEN", c.Token)
	if c.URL == "" {
		log.Fatal("daybook: not paired yet. run: daybook pair URL CODE NAME")
	}
	out := &cli.Client{URL: c.URL, Name: c.Name, Token: c.Token}
	if seed, err := keys.Decode(c.Key); err == nil && len(seed) == ed25519.SeedSize {
		out.Key = ed25519.NewKeyFromSeed(seed)
	}
	return out
}

func pair(ctx context.Context, url, code, name string, agent bool) error {
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return err
	}
	kind := "device"
	if agent {
		kind = "agent"
	}
	if _, err := (&cli.Client{URL: url}).Pair(ctx, code, name, kind, pub); err != nil {
		return err
	}
	b, _ := json.MarshalIndent(config{URL: url, Name: name, Key: keys.Encode(priv.Seed())}, "", "  ")
	if err := os.MkdirAll(filepath.Dir(configFile()), 0o700); err != nil {
		return err
	}
	fmt.Printf("paired as %s. key saved in %s\n", name, configFile())
	return os.WriteFile(configFile(), append(b, '\n'), 0o600)
}

func verify(dir string) error {
	if _, err := os.Stat(filepath.Join(dir, ".daybook", "vault")); err != nil {
		return fmt.Errorf("%s is not a vault", dir)
	}
	n, problems := vault.Verify(dir)
	devs := map[string]ed25519.PublicKey{}
	for _, d := range registry(dir).List() {
		devs[d.Name] = d.PublicKey()
	}
	signed := 0
	vault.Replay(filepath.Join(dir, ".daybook", "log.jsonl"), func(e vault.Entry, _ int64) {
		if e.Proof == "" {
			return
		}
		signed++
		c, err := keys.Verify(e.Proof, func(name string) ed25519.PublicKey { return devs[name] })
		// "@today" and "@me" in a signed path stand for names only the server knew.
		htp := strings.SplitN(c.Htp, "?", 2)[0]
		if err != nil || c.Iss != e.By || !(strings.Contains(htp, "@") || strings.HasSuffix(htp, "/"+e.Path)) || (e.Via == "api" && e.Hash != "" && c.Bh != e.Hash) {
			problems = append(problems, fmt.Sprintf("entry %d %s: proof does not hold up", e.Seq, e.Path))
		}
	})
	for _, p := range problems {
		fmt.Println(p)
	}
	fmt.Printf("%d changes, %d signed by a device key, %d problems\n", n, signed, len(problems))
	if len(problems) > 0 {
		os.Exit(1)
	}
	return nil
}
