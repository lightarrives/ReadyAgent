package configuration

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/gatewaymodels"
)

func TestSwitchSlowDiscoveryRefreshAndReuse(t *testing.T) {
	f := newCatalogFixture(t)
	f.withDesktop(t)
	m := f.manager
	const target = TargetCodexDesktop
	var calls atomic.Int32
	var configured []string
	var data []map[string]string
	for i := range 52 {
		name := fmt.Sprintf("custom-%d", i)
		if i < 14 {
			name = fmt.Sprintf("claude-test-%d", i)
			configured = append(configured, name)
		} else if i < 26 {
			name = fmt.Sprintf("gpt-test-%d", i)
		}
		data = append(data, map[string]string{"id": name})
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		if r.Method != "GET" || r.URL.Path != "/v1/models" {
			t.Error("unexpected inference or wrong route")
			w.WriteHeader(400)
			return
		}
		time.Sleep(750 * time.Millisecond)
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{"data": data})
	}))
	defer server.Close()
	profile := CodexProfile(GatewayProfile{Version: testProfile, BaseURL: "https://relay.example/v1", Model: configured[0], DesktopModels: configured})
	m.profiles[EnvironmentProd][TargetCodexCLI] = profile
	m.gatewayModelIDs = func(ctx context.Context, id, base string) ([]string, error) {
		if id != target || base != profile.BaseURL {
			t.Fatal("wrong profile")
		}
		return gatewaymodels.List(ctx, server.Client(), server.URL+"/v1", "test-only")
	}
	var probes atomic.Int32
	m.codexCommand = func(ctx context.Context, path string, args []string, home string) ([]byte, error) {
		probes.Add(1)
		return f.run(ctx, path, args, home)
	}
	check := func(count, gpt int) {
		t.Helper()
		models, err := decodeCodexCatalog(mustReadFile(t, m.codexCatalogPath()))
		found := 0
		for _, row := range models {
			if strings.HasPrefix(row["slug"].(string), "gpt-") && row["visibility"] == "list" {
				found++
			}
		}
		if err != nil || len(models) != count || found != gpt {
			t.Fatalf("got %d models, %d GPT: %v", len(models), found, err)
		}
	}
	start := time.Now()
	f.switchTo(t, target)
	t.Logf("cold switch %v, subprocess probes=%d, GETs=%d", time.Since(start), probes.Load(), calls.Load())
	if calls.Load() != 0 {
		t.Fatal("foreground waited for discovery")
	}
	check(14, 0)
	refresh := func(want string) {
		t.Helper()
		status, _, err := m.PrepareCodexDesktop(context.Background(), f.installs[target].InstallationID)
		if err != nil || status != want {
			t.Fatalf("refresh %q: %v", status, err)
		}
	}
	start = time.Now()
	refresh("added")
	check(52, 12)
	if ids := m.PickerModels(TargetCodexCLI, profile.Version, profile.BaseURL); len(ids) != 52 {
		t.Fatal("employee fallback incomplete")
	}
	if len(m.PickerModels(TargetClaudeCLI, profile.Version, profile.BaseURL)) != 0 {
		t.Fatal("crossed protocols")
	}
	t.Logf("refresh %v, 52 models, 12 selectable GPT, GETs=%d", time.Since(start), calls.Load())
	if calls.Load() != 1 {
		t.Fatal("duplicate discovery")
	}
	f.restore(t, target)
	probes.Store(0)
	start = time.Now()
	f.switchTo(t, target)
	check(52, 12)
	t.Logf("warm switch %v, subprocess probes=%d", time.Since(start), probes.Load())
	if probes.Load() != 0 || calls.Load() != 1 {
		t.Fatal("revalidated unchanged binaries or repeated discovery")
	}
	m.recentCodexVersion = func(string) string { return "0.136.0" }
	if _, err := m.PlanWithType(context.Background(), target, f.installs[target].InstallationID, PlanTypeSwitchGlobal); !errors.Is(err, ErrVersionTooOld) {
		t.Fatalf("desktop switch accepted downgraded shared CLI: %v", err)
	}
	m.recentCodexVersion = nil
	m.gatewayModelIDs = func(context.Context, string, string) ([]string, error) { return nil, context.DeadlineExceeded }
	refresh("cached")
	check(52, 12)
	m.gatewayModelIDs = func(context.Context, string, string) ([]string, error) { return []string{configured[0]}, nil }
	refresh("updated")
	check(1, 0)
	f.restore(t, target)
	f.switchTo(t, target)
	check(1, 0)
	for _, change := range []string{"key", "endpoint"} {
		other := profile
		if change == "key" {
			other.Version = "new-revision"
		} else {
			other.BaseURL = "https://other.example/v1"
		}
		if m.readPicker(target, other).Record != nil {
			t.Fatal("cache crossed " + change)
		}
	}
}

func TestClaudeLateRefreshAfterRestoreCannotReapply(t *testing.T) {
	f := newDesktopPickerFixture(t)
	const target = TargetClaudeDesktop
	f.switchTo(t, target)
	refresh := func(fn func(context.Context, GatewayProfile) ([]string, error)) error {
		_, _, err := f.manager.PrepareClaudeDesktop(context.Background(), f.installs[target].InstallationID, fn)
		return err
	}
	if err := refresh(func(context.Context, GatewayProfile) ([]string, error) { return []string{"claude-fresh"}, nil }); err != nil {
		t.Fatal(err)
	}
	f.restore(t, target)
	f.switchTo(t, target)
	if !strings.Contains(string(mustReadFile(t, f.manager.claudeDesktopConfigPath())), "claude-fresh") {
		t.Fatal("did not reuse verified Claude list")
	}
	err := refresh(func(context.Context, GatewayProfile) ([]string, error) {
		f.restore(t, target)
		return []string{"claude-late"}, nil
	})
	if !errors.Is(err, ErrPreconditionChanged) {
		t.Fatalf("stale refresh: %v", err)
	}
	if status, err := f.manager.GlobalStatus(context.Background(), target); err != nil || status.SwitchedByReadyAgent {
		t.Fatal("late write after restore")
	}
}

func TestRefreshNeverClobbersConcurrentCatalogEdit(t *testing.T) {
	f := newCatalogFixture(t)
	f.withDesktop(t)
	m := f.manager
	const target = TargetCodexDesktop
	m.profiles[EnvironmentProd][TargetCodexCLI] = CodexProfile(GatewayProfile{Version: testProfile, BaseURL: "https://example.test/v1", Model: "first", DesktopModels: []string{"first"}})
	f.switchTo(t, target)
	m.gatewayModelIDs = func(context.Context, string, string) ([]string, error) {
		mustWriteFile(t, m.codexCatalogPath(), []byte("external edit"), 0600)
		return []string{"late"}, nil
	}
	_, _, err := m.PrepareCodexDesktop(context.Background(), f.installs[target].InstallationID)
	if !errors.Is(err, ErrPreconditionChanged) || string(mustReadFile(t, m.codexCatalogPath())) != "external edit" {
		t.Fatalf("stale write: %v", err)
	}
}

func TestBYOKSwitchWithoutKeychainPickerHint(t *testing.T) {
	f := newCatalogFixture(t)
	f.withDesktop(t)
	m := f.manager
	const revision = "byok-123456789abcdef0123456789abcdef0"
	m.resolveAuthorization = func(context.Context, string) (AuthorizationProfile, error) {
		return AuthorizationProfile{Environment: EnvironmentProd, ProfileVersion: revision}, nil
	}
	m.profiles[EnvironmentProd][TargetCodexCLI] = CodexProfile(GatewayProfile{
		Version: revision, BaseURL: "https://relay.example/v1", Model: "gpt-test",
	})
	m.gatewayModelIDs = func(context.Context, string, string) ([]string, error) {
		t.Fatal("oversized keychain hint blocked the switch on discovery")
		return nil, nil
	}
	f.switchTo(t, TargetCodexDesktop)
	rows, err := decodeCodexCatalog(mustReadFile(t, m.codexCatalogPath()))
	if err != nil || len(rows) != 1 || rows[0]["slug"] != "gpt-test" {
		t.Fatal("selected model missing from bootstrap catalog")
	}
}
