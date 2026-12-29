package keys

import (
	"os"
	"testing"
	"time"
)

func TestRemovedDevicesKeepTheirName(t *testing.T) {
	r := &Registry{Dir: t.TempDir()}
	pair := func(name string) error {
		code, err := r.NewCode(time.Minute, "")
		if err != nil {
			t.Fatal(err)
		}
		return r.Pair(code, Device{Name: name, Kind: "device"})
	}
	if err := pair("phone"); err != nil {
		t.Fatal(err)
	}
	if err := r.Revoke("phone"); err != nil {
		t.Fatal(err)
	}
	if d := r.List()[0]; !d.Revoked || d.Removed {
		t.Fatalf("after one revoke: %+v", d)
	}
	if err := r.Revoke("phone"); err != nil {
		t.Fatal(err)
	}
	if d := r.List()[0]; !d.Revoked || !d.Removed {
		t.Fatalf("after two revokes: %+v", d)
	}
	if r.ByName("phone") != nil {
		t.Fatal("a removed device still signs in")
	}
	if err := pair("phone"); err == nil {
		t.Fatal("the name of a removed device was handed out again")
	}
}

func TestDamagedListIsNotReplaced(t *testing.T) {
	r := &Registry{Dir: t.TempDir()}
	code, err := r.NewCode(time.Minute, "")
	if err != nil {
		t.Fatal(err)
	}
	os.WriteFile(r.file(), []byte(`[{"name":"mac"`), 0o600)
	if err := r.Pair(code, Device{Name: "phone", Kind: "device"}); err == nil {
		t.Fatal("paired over a damaged list")
	}
}
