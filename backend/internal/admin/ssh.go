package admin

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"runtime"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/shyamzzp/agents-deck/backend/internal/deskterm"
	"github.com/shyamzzp/agents-deck/backend/internal/hats"
	"github.com/shyamzzp/agents-deck/backend/internal/model"
	"github.com/shyamzzp/agents-deck/backend/internal/sshdeck"
)

type sshState struct {
	GroupCells map[string]int `json:"groupCells,omitempty"`
	GroupSlots map[string]int `json:"groupSlots,omitempty"`
	Pinned     []string       `json:"pinned,omitempty"`
	Terminal   bool           `json:"terminal"`
	Host       string         `json:"host"`
	Connection string         `json:"connection"`
	Sessions   []model.Agent  `json:"sessions"`
	LastSeen   time.Time      `json:"lastSeen"`
}

type sshWatch struct {
	mu         sync.Mutex
	state      sshState
	cancel     context.CancelFunc
	retry      time.Time
	generation uint64
}

func (a *Admin) sshDashboard(w http.ResponseWriter, r *http.Request) {
	m := &a.ssh
	m.mu.Lock()
	defer m.mu.Unlock()
	if r.Method == http.MethodPost {
		var body struct {
			Host *string `json:"host"`
		}
		if readBody(r, 1024, &body) != nil || body.Host == nil {
			writeErr(w, 400, "provide an SSH host")
			return
		}
		host := strings.TrimSpace(*body.Host)
		if len(host) > 253 || host != "" && !sshdeck.ValidHost(host) {
			writeErr(w, 400, "use an SSH alias or user@hostname")
			return
		}
		if err := a.editConfig(func(c map[string]any) error { c["sshCodexHost"] = host; return nil }); err != nil {
			writeErr(w, 500, err.Error())
			return
		}
	}
	writeJSON(w, 200, a.sshSnapshot(nil))
}

// Caller holds a.ssh.mu. Seed a newly pinned session until the watcher emits
// its first snapshot so subsequent dashboard reads also see the selection.
func (a *Admin) sshSnapshot(added *model.Agent) sshState {
	m := &a.ssh
	cfg := a.readConfig()
	host := str(cfg, "sshCodexHost", "")
	pins := sshPins(cfg, host)
	if host != m.state.Host || !slices.Equal(pins, m.state.Pinned) {
		if m.cancel != nil {
			m.cancel()
		}
		m.generation++
		m.cancel = nil
		m.retry = time.Time{}
		if host != m.state.Host {
			m.state = sshState{Host: host}
		}
		m.state.Pinned = pins
	}
	if added != nil && slices.Contains(pins, added.ID) &&
		!slices.ContainsFunc(m.state.Sessions, func(s model.Agent) bool { return s.ID == added.ID }) {
		m.state.Sessions = append(m.state.Sessions, *added)
	}
	if host != "" && sshdeck.ValidHost(host) && m.cancel == nil && !time.Now().Before(m.retry) && !a.Demo {
		ctx, cancel := context.WithCancel(context.Background())
		m.cancel = cancel
		if m.state.Connection == "" {
			m.state.Connection = "connecting"
		}
		go m.run(ctx, host, m.generation, pins)
	}
	state := m.state
	if hidden, _ := cfg["sshDeckDismissed"].(map[string]any); len(hidden) != 0 {
		state.Sessions = slices.DeleteFunc(slices.Clone(state.Sessions), func(agent model.Agent) bool {
			return hidden[host+"/"+agent.ID] == true
		})
	}
	assignments, _ := cfg["sshDeckGroups"].(map[string]any)
	cells, _ := cfg["sshDeckCells"].(map[string]any)
	for _, id := range pins {
		if slot, ok := assignments[host+"/"+id].(float64); ok {
			if state.GroupSlots == nil {
				state.GroupSlots = map[string]int{}
			}
			state.GroupSlots[id] = int(slot)
			if cell, ok := cells[host+"/"+id].(float64); ok {
				if state.GroupCells == nil {
					state.GroupCells = map[string]int{}
				}
				state.GroupCells[id] = int(cell)
			}
		}
	}
	state.Terminal = runtime.GOOS == "darwin"
	if state.Connection == "online" && time.Since(state.LastSeen) > 30*time.Second {
		state.Connection = "offline"
	}
	return state
}

func (m *sshWatch) run(ctx context.Context, host string, generation uint64, pins []string) {
	// No inherited tunnels, agent forwarding or interactive prompts.
	cmd, cmdErr := sshdeck.Command(ctx, host, "watch", strings.Join(pins, " "))
	defer func() {
		m.mu.Lock()
		defer m.mu.Unlock()
		if generation == m.generation {
			m.cancel()
			m.cancel = nil
			m.state.Connection = "offline"
			m.retry = time.Now().Add(8 * time.Second)
		}
	}()
	if cmdErr != nil {
		return
	}
	out, err := cmd.StdoutPipe()
	if err != nil || cmd.Start() != nil {
		return
	}
	defer cmd.Wait()
	// A hung helper can coexist with a healthy SSH connection.
	timer := time.AfterFunc(40*time.Second, func() { _ = cmd.Process.Kill() })
	defer timer.Stop()
	scanner := bufio.NewScanner(out)
	scanner.Buffer(make([]byte, 4096), 2<<20)
	for scanner.Scan() {
		var sessions []model.Agent
		if err := json.Unmarshal(scanner.Bytes(), &sessions); err != nil || len(sessions) > 32+len(pins) {
			break
		}
		for i := range sessions {
			if sessions[i].Hat == nil && sessions[i].Cwd != "" {
				hat := hats.Auto(sessions[i].Cwd)
				sessions[i].Hat = &hat
			}
		}
		timer.Reset(40 * time.Second)
		m.mu.Lock()
		if generation != m.generation {
			m.mu.Unlock()
			break
		}
		m.state.Sessions = sessions
		m.state.LastSeen = time.Now()
		m.state.Connection = "online"
		m.mu.Unlock()
	}
	_ = cmd.Process.Kill()
}

// Only the signed-in local dashboard can request a Terminal window.
// Pass each SSH argument as a separate AppleScript parameter.
func (a *Admin) sshAttach(w http.ResponseWriter, r *http.Request) {
	if runtime.GOOS != "darwin" {
		writeErr(w, 400, "use agentctl attach --ssh from a terminal")
		return
	}
	var req struct{ Host, ID string }
	if readBody(r, 1024, &req) != nil {
		writeErr(w, 400, "invalid session")
		return
	}
	a.ssh.mu.Lock()
	snapshot := a.ssh.state
	a.ssh.mu.Unlock()
	found := false
	for _, s := range snapshot.Sessions {
		if s.ID == req.ID {
			found = true
			break
		}
	}
	if !found || snapshot.Host != req.Host || snapshot.Connection != "online" || time.Since(snapshot.LastSeen) > 30*time.Second {
		writeErr(w, 409, "refresh the deck and select an online session")
		return
	}
	inv, err := a.terminalInventory(r.Context())
	if err != nil {
		writeErr(w, 503, err.Error())
		return
	}
	if inv.Host != req.Host {
		writeErr(w, 409, "SSH host changed")
		return
	}
	if p := inv.Remote[req.ID]; p.App != "" {
		if err := deskterm.Focus(r.Context(), p, "pane"); err != nil {
			writeErr(w, 409, err.Error())
			return
		}
		writeJSON(w, 200, map[string]string{"focused": p.Label()})
		return
	}
	cmd, err := sshdeck.Command(r.Context(), req.Host, "attach", req.ID)
	if err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
	defer cancel()
	if err := deskterm.OpenCommand(ctx, inv.Preferred, cmd.Path, cmd.Args[1:]...); err != nil {
		writeErr(w, 500, "could not open Terminal; run agentctl attach --ssh "+req.ID)
		return
	}
	writeJSON(w, 200, map[string]bool{"opened": true})
}

// CloudState is the chosen remote sessions as a paired device may see them.
// Reading it also starts the watcher, which is what keeps a phone opening
// the page from waiting on somebody opening Settings first.
func (a *Admin) CloudState() model.Cloud {
	a.ssh.mu.Lock()
	defer a.ssh.mu.Unlock()
	state := a.sshSnapshot(nil)
	out := model.Cloud{
		Configured: state.Host != "",
		Host:       state.Host,
		Connection: state.Connection,
		LastSeen:   state.LastSeen,
		Sessions:   []model.Agent{},
	}
	for _, session := range state.Sessions {
		if slices.Contains(state.Pinned, session.ID) {
			out.Sessions = append(out.Sessions, session)
		}
	}
	return out
}

// SendToCloud puts text on a chosen session's Codex queue. A device may ask
// for this, so the session has to be one chosen on this computer and one the
// host is still reporting; the local dashboard's own send (message) is looser
// on purpose, since whoever is signed in there can see every session anyway.
func (a *Admin) SendToCloud(ctx context.Context, id, text string) (int, error) {
	if strings.TrimSpace(text) == "" || len(text) > 8192 || strings.IndexFunc(text, unicode.IsControl) >= 0 {
		return http.StatusBadRequest, errors.New("send a single line of up to 8192 bytes")
	}
	a.ssh.mu.Lock()
	state := a.sshSnapshot(nil)
	a.ssh.mu.Unlock()
	reported := slices.ContainsFunc(state.Sessions, func(s model.Agent) bool { return s.ID == id })
	if !deskterm.ValidID(id) || !reported || !slices.Contains(state.Pinned, id) || state.Connection != "online" {
		return http.StatusConflict, errors.New("choose this session on the Mac and wait for the host to answer")
	}
	cmd, err := sshdeck.Command(ctx, state.Host, "queue", id)
	if err != nil {
		return http.StatusBadRequest, err
	}
	cmd.Stdin = strings.NewReader(text)
	if err := cmd.Run(); err != nil {
		return http.StatusBadGateway, errors.New("the host did not confirm delivery: check the session before sending again")
	}
	return http.StatusNoContent, nil
}
