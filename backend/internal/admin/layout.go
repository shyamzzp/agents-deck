package admin

import (
	"errors"
	"net/http"
	"strings"

	"github.com/shyamzzp/agents-deck/backend/internal/layout"
)

// Each screen's deck is kept here, under the pairing name of the device that
// draws it, so an iPhone and an iPad are two layouts and not one. The phones
// only read theirs; setting one up happens on this computer, in Settings.
const layoutsKey = "deviceLayouts"

func deviceLayouts(cfg map[string]any) map[string]any {
	if all, ok := cfg[layoutsKey].(map[string]any); ok {
		return all
	}
	return map[string]any{}
}

// DeviceLayout is the deck a device draws. [form] is what the device says it
// is ("phone", "tablet"), which is remembered so Settings can tell an iPhone
// from an iPad without anybody naming them carefully; a device with nothing
// saved gets the default for its screen.
func (a *Admin) DeviceLayout(device, form string) map[string]any {
	device = strings.TrimSpace(device)
	cfg := a.readConfig()
	saved, _ := deviceLayouts(cfg)[device].(map[string]any)
	if form == "" {
		if was, ok := saved["form"].(string); ok {
			form = was
		}
	}
	out, err := layout.Clean(form, saved)
	if err != nil {
		// Saved values are cleaned on the way in, so this is a file somebody
		// edited by hand. The screen gets a deck it can draw rather than none.
		out = layout.Default(form)
	}
	// Whether this device's deck was set up here, or is only the default for
	// its screen. A screen that kept its own layout before layouts moved to
	// the Mac uses this to hand that layout over, once.
	out["stored"] = len(saved) > 1 || (len(saved) == 1 && saved["form"] == nil)
	if device == "" || form == "" {
		return out
	}
	// Remember what kind of screen asked, so the Screens page can say which
	// row is the phone. Written only when it changes: this is read on every
	// launch and reconnect.
	if was, _ := saved["form"].(string); was != form {
		_ = a.editConfig(func(cfg map[string]any) error {
			all := deviceLayouts(cfg)
			entry, _ := all[device].(map[string]any)
			if entry == nil {
				entry = map[string]any{}
			}
			entry["form"] = form
			all[device] = entry
			cfg[layoutsKey] = all
			return nil
		})
	}
	return out
}

// deviceLayout serves and sets one device's deck:
// GET  /admin/v1/devices/{name}/layout
// POST /admin/v1/devices/{name}/layout
func (a *Admin) deviceLayoutHandler(w http.ResponseWriter, r *http.Request) {
	device := strings.TrimSpace(r.PathValue("name"))
	if device == "" || len(device) > 64 {
		writeErr(w, 400, "which device?")
		return
	}
	if r.Method == http.MethodGet {
		writeJSON(w, 200, a.DeviceLayout(device, ""))
		return
	}
	var body map[string]any
	if readBody(r, 16<<10, &body) != nil {
		writeErr(w, 400, "send the layout as JSON")
		return
	}
	form, _ := body["form"].(string)
	if form == "" {
		saved, _ := deviceLayouts(a.readConfig())[device].(map[string]any)
		form, _ = saved["form"].(string)
	}
	clean, err := layout.Clean(form, body)
	if err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	if err := a.editConfig(func(cfg map[string]any) error {
		all := deviceLayouts(cfg)
		if len(all) > 64 {
			if _, known := all[device]; !known {
				return errors.New("too many screens are set up already")
			}
		}
		all[device] = clean
		cfg[layoutsKey] = all
		return nil
	}); err != nil {
		writeErr(w, 409, err.Error())
		return
	}
	writeJSON(w, 200, clean)
}

// screens is every device that has a deck set up here, with the one the
// Screens page draws for a device that has never asked for one.
func (a *Admin) screens(w http.ResponseWriter, r *http.Request) {
	all := deviceLayouts(a.readConfig())
	out := make([]map[string]any, 0, len(all))
	for _, name := range layout.Names(all) {
		entry, _ := all[name].(map[string]any)
		form, _ := entry["form"].(string)
		clean, err := layout.Clean(form, entry)
		if err != nil {
			clean = layout.Default(form)
		}
		clean["device"] = name
		out = append(out, clean)
	}
	writeJSON(w, 200, map[string]any{"screens": out})
}

// SeedLayout takes a deck from the screen that drew it, once. It is how a
// phone that kept its own layout before they moved here hands that layout
// over rather than losing it: a screen already set up on this computer is
// never overwritten from a device, since this is where screens are set up.
func (a *Admin) SeedLayout(device, form string, body map[string]any) (int, error) {
	device = strings.TrimSpace(device)
	if device == "" || len(device) > 64 {
		return http.StatusBadRequest, errors.New("which device?")
	}
	saved, _ := deviceLayouts(a.readConfig())[device].(map[string]any)
	if len(saved) > 1 || (len(saved) == 1 && saved["form"] == nil) {
		return http.StatusConflict, errors.New("this screen is already set up on this computer")
	}
	if form == "" {
		form, _ = saved["form"].(string)
	}
	clean, err := layout.Clean(form, body)
	if err != nil {
		return http.StatusBadRequest, err
	}
	if err := a.editConfig(func(cfg map[string]any) error {
		all := deviceLayouts(cfg)
		all[device] = clean
		cfg[layoutsKey] = all
		return nil
	}); err != nil {
		return http.StatusConflict, err
	}
	return http.StatusNoContent, nil
}
