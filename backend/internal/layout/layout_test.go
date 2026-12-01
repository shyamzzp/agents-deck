package layout

import (
	"encoding/json"
	"testing"
)

func parse(t *testing.T, s string) map[string]any {
	t.Helper()
	var m map[string]any
	if err := json.Unmarshal([]byte(s), &m); err != nil {
		t.Fatal(err)
	}
	return m
}

func TestDefaultsDifferByScreen(t *testing.T) {
	phone := Default(Phone)["default"].([]any)
	tablet := Default(Tablet)["default"].([]any)
	if phone[0] == tablet[0] && phone[1] == tablet[1] {
		t.Fatal("a phone and a tablet get the same grid")
	}
	if Max(Phone) >= Max(Tablet) {
		t.Fatal("a phone is allowed as much room as a tablet")
	}
	if FormFor(390) != Phone || FormFor(1024) != Tablet || FormFor(0) != Tablet {
		t.Fatal("the line between a phone and a tablet moved")
	}
}

func TestCleanKeepsWhatItUnderstands(t *testing.T) {
	in := parse(t, `{
		"default": [4, 6], "needsYou": [3, 3], "ring": 2,
		"theme": "tokyo-night", "artifacts": "image",
		"titles": {"0": "  front  ", "-1": "asking", "2": "   "},
		"pages": {"1": [2, 2]},
		"haptics": {"on": true, "strength": 0.5, "page": false},
		"nonsense": {"go": "away"}
	}`)
	out, err := Clean(Tablet, in)
	if err != nil {
		t.Fatal(err)
	}
	if got := out["default"].([]any); got[0] != 4 || got[1] != 6 {
		t.Fatalf("default %v", got)
	}
	if _, there := out["nonsense"]; there {
		t.Fatal("kept something it does not understand")
	}
	titles := out["titles"].(map[string]any)
	if titles["0"] != "front" || titles["-1"] != "asking" {
		t.Fatalf("titles %v", titles)
	}
	if _, there := titles["2"]; there {
		t.Fatal("kept a page named with spaces")
	}
	if out["form"] != Tablet || out["artifacts"] != "image" {
		t.Fatalf("form or kind lost: %v", out)
	}
	if h := out["haptics"].(map[string]any); h["on"] != true || h["page"] != false {
		t.Fatalf("haptics %v", h)
	}
}

func TestCleanRefusesWhatAScreenCannotDraw(t *testing.T) {
	for _, bad := range []struct{ form, body string }{
		{Phone, `{"default": [8, 4]}`},  // eight across on a phone
		{Tablet, `{"default": [9, 4]}`}, // wider than any screen
		{Tablet, `{"default": [1, 4]}`}, // one column is not a grid
		{Tablet, `{"default": [4]}`},
		{Tablet, `{"default": "wide"}`},
		{Tablet, `{"default": [4.5, 4]}`},
		{Tablet, `{"ring": 5}`},
		{Tablet, `{"artifacts": "video"}`},
		{Tablet, `{"pages": {"later": [4, 4]}}`},
		{Tablet, `{"titles": {"0": "a name far too long to fit under a page"}}`},
	} {
		if _, err := Clean(bad.form, parse(t, bad.body)); err == nil {
			t.Errorf("%s accepted %s", bad.form, bad.body)
		}
	}
	// Seven across is fine on a phone, eight is not.
	if _, err := Clean(Phone, parse(t, `{"default": [7, 4]}`)); err != nil {
		t.Errorf("seven across on a phone: %v", err)
	}
}

func TestCleanOfNothingIsTheDefault(t *testing.T) {
	out, err := Clean(Phone, nil)
	if err != nil {
		t.Fatal(err)
	}
	if out["form"] != Phone {
		t.Fatalf("form %v", out["form"])
	}
	if _, ok := out["pages"].(map[string]any); !ok {
		t.Fatal("a layout always has its pages, even empty")
	}
}
