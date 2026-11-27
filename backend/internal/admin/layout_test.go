package admin

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"testing"
)

func seedAdmin(t *testing.T) *Admin {
	t.Helper()
	dir := t.TempDir()
	cfg := filepath.Join(dir, "config.json")
	if err := os.WriteFile(cfg, []byte("{}"), 0600); err != nil {
		t.Fatal(err)
	}
	return &Admin{Config: cfg, DataDir: dir}
}

func layoutBody(t *testing.T, s string) map[string]any {
	t.Helper()
	var m map[string]any
	if err := json.Unmarshal([]byte(s), &m); err != nil {
		t.Fatal(err)
	}
	return m
}

// A screen that kept its own deck hands it over once, and never again: this
// computer is where a screen is set up.
func TestSeedLayoutIsTakenOnce(t *testing.T) {
	a := seedAdmin(t)
	if stored := a.DeviceLayout("pocket", "phone")["stored"]; stored != false {
		t.Fatalf("a device with nothing saved reads as set up: %v", stored)
	}
	code, err := a.SeedLayout("pocket", "phone", layoutBody(t, `{"default":[4,6],"ring":2}`))
	if err != nil || code != http.StatusNoContent {
		t.Fatalf("first hand over: %d %v", code, err)
	}
	kept := a.DeviceLayout("pocket", "phone")
	if got := kept["default"].([]any); got[0] != 4 || got[1] != 6 {
		t.Fatalf("what was handed over was not kept: %v", got)
	}
	if kept["stored"] != true {
		t.Fatal("a screen set up here still reads as unset")
	}
	code, err = a.SeedLayout("pocket", "phone", layoutBody(t, `{"default":[2,2]}`))
	if err == nil || code != http.StatusConflict {
		t.Fatalf("a second hand over was taken: %d %v", code, err)
	}
	if got := a.DeviceLayout("pocket", "phone")["default"].([]any); got[0] != 4 {
		t.Fatalf("the second hand over overwrote the first: %v", got)
	}
}

// Asking for a layout remembers which kind of screen asked, and that alone
// does not count as having been set up here.
func TestAskingDoesNotCountAsSetUp(t *testing.T) {
	a := seedAdmin(t)
	a.DeviceLayout("pocket", "phone")
	again := a.DeviceLayout("pocket", "")
	if again["form"] != "phone" {
		t.Fatalf("the screen it reported was forgotten: %v", again["form"])
	}
	if again["stored"] != false {
		t.Fatal("asking for a deck counted as setting one up")
	}
	if code, err := a.SeedLayout("pocket", "phone", layoutBody(t, `{"default":[3,3]}`)); err != nil {
		t.Fatalf("hand over after asking: %d %v", code, err)
	}
}

// A screen cannot hand over a deck its screen could not draw.
func TestSeedLayoutIsBounded(t *testing.T) {
	a := seedAdmin(t)
	if code, err := a.SeedLayout("pocket", "phone", layoutBody(t, `{"default":[8,8]}`)); err == nil || code != http.StatusBadRequest {
		t.Fatalf("eight across on a phone was taken: %d %v", code, err)
	}
}
