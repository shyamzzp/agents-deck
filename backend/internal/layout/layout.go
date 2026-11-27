// Package layout keeps each screen's own deck: how many tiles across and
// down, how thick the context ring is drawn, what the pages are called.
//
// It used to live on the screen itself, written to a settings file on the
// phone. It lives here because the Mac is where the deck is set up: a phone
// and a tablet are different shapes and want different grids, so a layout
// belongs to the device that draws it, named by its pairing name.
package layout

import (
	"errors"
	"fmt"
	"math"
	"sort"
	"strconv"
	"strings"
)

// The screens a layout can be for. A phone is given less room than a tablet
// because the same grid is not readable on both: eight tiles across 390
// points is a row of thumbnails.
const (
	Phone  = "phone"
	Tablet = "tablet"
	Desk   = "desk" // the desk panel and the menu bar deck
)

// How wide and tall a page may be set. Below two a page is not a grid; the
// top is what the screen has the room for.
const (
	MinSide    = 2
	PhoneMax   = 7
	TabletMax  = 8
	MaxTitle   = 24 // characters of a page's name
	MaxTitles  = 32 // pages that may be named
	MaxPages   = 32 // pages that may have a shape of their own
	MaxRingDot = 8.0
)

// RingWidths is how thick the context gauge around a card may be drawn.
var RingWidths = []float64{1, 2, 3, 4, 6, 8}

// ArtifactKinds is what the artifacts page may be filtered to; "" is all.
var ArtifactKinds = []string{"", "link", "page", "document", "image", "sheet"}

// Max is the widest and tallest a page may be on that screen.
func Max(form string) int {
	if form == Phone {
		return PhoneMax
	}
	return TabletMax
}

// Default is the deck a screen gets before anybody sets one up. A tablet has
// the room for 25 agents at once; a phone shows fewer, larger tiles, since
// the whole point of the deck on a phone is reading it at a glance.
func Default(form string) map[string]any {
	side := []any{5, 5}
	if form == Phone {
		side = []any{3, 5}
	}
	return map[string]any{
		"form":    formOf(form),
		"default": side,
		"ring":    4.0,
		"pages":   map[string]any{},
	}
}

func formOf(form string) string {
	switch form {
	case Phone, Tablet, Desk:
		return form
	default:
		return Tablet
	}
}

// FormFor names the screen a device reported: its shortest side in points,
// at the line the deck already draws between a phone and a tablet.
func FormFor(shortestSide int) string {
	if shortestSide > 0 && shortestSide < 600 {
		return Phone
	}
	return Tablet
}

// Clean is a layout as it may be stored: everything the deck understands,
// bounded by what [form] can draw, and nothing else. It refuses rather than
// trims where a value would change the deck into something nobody asked
// for, so a mistake in Settings is a message and not a broken screen.
func Clean(form string, in map[string]any) (map[string]any, error) {
	out := Default(form)
	if in == nil {
		return out, nil
	}
	max := Max(form)
	if shape, err := shape(in["default"], max, "the deck's shape"); err != nil {
		return nil, err
	} else if shape != nil {
		out["default"] = shape
	}
	if shape, err := shape(in["needsYou"], max, "the Needs you screen"); err != nil {
		return nil, err
	} else if shape != nil {
		out["needsYou"] = shape
	}
	pages := map[string]any{}
	if raw, ok := in["pages"].(map[string]any); ok {
		if len(raw) > MaxPages {
			return nil, fmt.Errorf("at most %d pages may have a shape of their own", MaxPages)
		}
		for key, value := range raw {
			page, err := strconv.Atoi(key)
			if err != nil || page < 0 || page >= MaxPages {
				return nil, fmt.Errorf("page %q is not a page", key)
			}
			shape, err := shape(value, max, "page "+strconv.Itoa(page+1))
			if err != nil {
				return nil, err
			}
			if shape != nil {
				pages[key] = shape
			}
		}
	}
	out["pages"] = pages
	if raw, ok := number(in["ring"]); ok {
		found := false
		for _, w := range RingWidths {
			found = found || math.Abs(w-raw) < 0.01
		}
		if !found {
			return nil, errors.New("the ring is drawn 1, 2, 3, 4, 6 or 8 points thick")
		}
		out["ring"] = raw
	}
	if theme, ok := in["theme"].(string); ok && strings.TrimSpace(theme) != "" {
		if len(theme) > 64 {
			return nil, errors.New("that is not a colour scheme's name")
		}
		out["theme"] = theme
	}
	if kind, ok := in["artifacts"].(string); ok && kind != "" {
		known := false
		for _, k := range ArtifactKinds {
			known = known || k == kind
		}
		if !known {
			return nil, fmt.Errorf("%q is not a kind of artifact", kind)
		}
		out["artifacts"] = kind
	}
	if raw, ok := in["titles"].(map[string]any); ok && len(raw) > 0 {
		if len(raw) > MaxTitles {
			return nil, fmt.Errorf("at most %d pages may be named", MaxTitles)
		}
		titles := map[string]any{}
		for key, value := range raw {
			// -1 is the "Needs you" screen, which is a page you swipe to
			// like any other even though the deck does not number it.
			page, err := strconv.Atoi(key)
			if err != nil || page < -1 || page >= MaxPages {
				return nil, fmt.Errorf("page %q is not a page", key)
			}
			name, ok := value.(string)
			if !ok {
				return nil, fmt.Errorf("page %q needs a name", key)
			}
			if name = strings.TrimSpace(name); name == "" {
				continue
			}
			if len([]rune(name)) > MaxTitle {
				return nil, fmt.Errorf("a page's name is at most %d characters", MaxTitle)
			}
			titles[key] = name
		}
		if len(titles) > 0 {
			out["titles"] = titles
		}
	}
	if raw, ok := in["haptics"].(map[string]any); ok {
		haptics := map[string]any{"on": raw["on"] == true}
		if strength, ok := number(raw["strength"]); ok && strength >= 0 && strength <= 1 {
			haptics["strength"] = strength
		}
		for _, when := range []string{"page", "tile", "send", "alert"} {
			if on, there := raw[when]; there {
				haptics[when] = on == true
			}
		}
		out["haptics"] = haptics
	}
	return out, nil
}

// shape reads [columns, rows], or nil when there is nothing there.
func shape(v any, max int, what string) ([]any, error) {
	if v == nil {
		return nil, nil
	}
	pair, ok := v.([]any)
	if !ok || len(pair) != 2 {
		return nil, fmt.Errorf("%s is two numbers, across and down", what)
	}
	out := make([]any, 2)
	for i, side := range pair {
		n, ok := number(side)
		if !ok || n != math.Trunc(n) {
			return nil, fmt.Errorf("%s is two whole numbers", what)
		}
		if int(n) < MinSide || int(n) > max {
			return nil, fmt.Errorf("%s is between %d and %d on this screen", what, MinSide, max)
		}
		out[i] = int(n)
	}
	return out, nil
}

func number(v any) (float64, bool) {
	switch n := v.(type) {
	case float64:
		return n, true
	case int:
		return float64(n), true
	}
	return 0, false
}

// Names are the devices that have a layout, in a steady order.
func Names(all map[string]any) []string {
	out := make([]string, 0, len(all))
	for name := range all {
		out = append(out, name)
	}
	sort.Strings(out)
	return out
}
