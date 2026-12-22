package configuration

import (
	"context"
	"errors"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/gatewaymodels"
)

func TestCodexOpenRefreshesActiveProviderOnce(t *testing.T) {
	for _, tc := range []struct{ base, initial, added string }{
		{"https://api.beeaicloud.com/v1", "gpt-6.2-astra", "gpt-6.3-astra"},
		{"https://custom.example/openai/v1", "custom-1", "vendor/custom-2"},
		{"https://api.deepseek.com", "deepseek-flash", "deepseek-new"},
	} {
		t.Run(tc.base, func(t *testing.T) {
			f := newCatalogFixture(t)
			f.withDesktop(t)
			const target = TargetCodexDesktop
			f.manager.profiles[EnvironmentProd][TargetCodexCLI] = CodexProfile(GatewayProfile{Version: testProfile, BaseURL: tc.base, Model: tc.initial})
			ids := []string{tc.initial}
			calls := 0
			var failure error
			f.manager.gatewayModelIDs = func(ctx context.Context, id, base string) ([]string, error) {
				calls++
				if id != target || base != tc.base {
					t.Fatalf("wrong provider or target %s %s", id, base)
				}
				if failure == context.DeadlineExceeded {
					<-ctx.Done()
				}
				return ids, failure
			}
			open := func(want string, requests int) {
				t.Helper()
				calls = 0
				got, _, err := f.manager.PrepareCodexDesktop(context.Background(), f.installs[target].InstallationID)
				if err != nil || got != want || calls != requests {
					t.Fatalf("open got %q, %v, %d requests, want %q, %d", got, err, calls, want, requests)
				}
			}
			open("", 0)
			f.switchTo(t, target)
			path := f.manager.codexCatalogPath()
			ids = []string{tc.initial, tc.added}
			open("added", 1)
			models, err := decodeCodexCatalog(mustReadFile(t, path))
			if err != nil || len(models) != 2 || models[1]["slug"] != tc.added {
				t.Fatalf("missing new model: %v", err)
			}
			open("", 1)
			original := string(mustReadFile(t, f.codexPath))
			chosen := strings.Replace(original, "model = \""+tc.initial+"\"", "model = \""+tc.added+"\"", 1)
			if chosen == original {
				t.Fatal("missing default model")
			}
			mustWriteFile(t, f.codexPath, []byte(chosen), 0600)
			open("", 1)
			if string(mustReadFile(t, f.codexPath)) != chosen {
				t.Fatal("overrode the user's available model")
			}
			ids = []string{tc.initial}
			open("updated", 1)
			if strings.Contains(string(mustReadFile(t, path)), tc.added) || string(mustReadFile(t, f.codexPath)) != original {
				t.Fatal("delisted model retained")
			}
			ids = []string{tc.initial, tc.added}
			if err := os.Remove(f.codexPath); err != nil {
				t.Fatal(err)
			}
			open("added", 1)
			ids = append(ids, "deepseek-later")
			for range 2 {
				if err := f.manager.RefreshGlobalModelCatalog(context.Background(), target); err != nil {
					t.Fatal(err)
				}
			}
			open("added", 1)
			open("", 1)
			saved := string(mustReadFile(t, path))
			config := string(mustReadFile(t, f.codexPath))
			ids = nil
			f.manager.catalogPlanBudget = 50 * time.Millisecond
			failure = gatewaymodels.ErrInsufficientBalance
			open("insufficient_balance", 1)
			if string(mustReadFile(t, path)) != saved || string(mustReadFile(t, f.codexPath)) != config {
				t.Fatal("balance failure changed the last usable catalog or config")
			}
			failure = nil
			open("cached_empty", 1)
			if string(mustReadFile(t, path)) != saved || string(mustReadFile(t, f.codexPath)) != config {
				t.Fatal("empty response replaced verified list")
			}
			failure = gatewaymodels.ErrAccessDenied
			_, _, denied := f.manager.PrepareCodexDesktop(context.Background(), f.installs[target].InstallationID)
			if !errors.Is(denied, ErrCodexModelsUnavailable) || ValidationReason(denied) != "CATALOG_ACCESS_DENIED" {
				t.Fatalf("lost permission failure: %v", denied)
			}
			failure = nil
			_, _, empty := f.manager.PrepareCodexDesktop(context.Background(), f.installs[target].InstallationID)
			if ValidationReason(empty) != "CATALOG_NO_MODELS" {
				t.Fatalf("revived denied picker: %v", empty)
			}
			ids = []string{tc.initial, tc.added, "deepseek-later"}
			open("", 1)
			ids = nil
			for _, failure = range []error{gatewaymodels.ErrUnavailable, gatewaymodels.ErrDiscoveryUnsupported, context.DeadlineExceeded} {
				open("cached", 1)
				if string(mustReadFile(t, path)) != saved || string(mustReadFile(t, f.codexPath)) != config {
					t.Fatal("failure changed the last usable catalog or config")
				}
			}
			f.restore(t, target)
			open("", 0)
		})
	}
}

func TestCodexOpenRejectsDamagedCache(t *testing.T) {
	f := newCatalogFixture(t)
	f.withDesktop(t)
	const target = TargetCodexDesktop
	p := CodexProfile(GatewayProfile{Version: testProfile, BaseURL: "https://relay.example/v1", Model: "local-model"})
	f.manager.profiles[EnvironmentProd][TargetCodexCLI] = p
	f.manager.gatewayModelIDs = func(context.Context, string, string) ([]string, error) {
		return nil, gatewaymodels.ErrDiscoveryUnsupported
	}
	f.switchTo(t, target)
	mustWriteFile(t, f.manager.codexCatalogPath(), []byte("{}"), 0600)
	_, _, err := f.manager.PrepareCodexDesktop(context.Background(), f.installs[target].InstallationID)
	if !errors.Is(err, ErrCodexModelsUnavailable) {
		t.Fatalf("damaged fallback: %v", err)
	}
}

func TestCodexOpenKeyChangedDuringDiscovery(t *testing.T) {
	f := newCatalogFixture(t)
	f.withDesktop(t)
	const target = TargetCodexDesktop
	p := CodexProfile(GatewayProfile{Version: testProfile, BaseURL: "https://relay.example/v1", Model: "first"})
	f.manager.profiles[EnvironmentProd][TargetCodexCLI] = p
	f.manager.gatewayModelIDs = func(context.Context, string, string) ([]string, error) { return []string{"first"}, nil }
	f.switchTo(t, target)
	path := f.manager.codexCatalogPath()
	before := string(mustReadFile(t, path))
	for _, offline := range []bool{true, false} {
		revision := p.Version
		f.manager.resolveAuthorization = func(context.Context, string) (AuthorizationProfile, error) {
			return AuthorizationProfile{Environment: EnvironmentProd, ProfileVersion: revision}, nil
		}
		f.manager.gatewayModelIDs = func(context.Context, string, string) ([]string, error) {
			revision = "another-key"
			if offline {
				return nil, gatewaymodels.ErrUnavailable
			}
			return []string{"from-old-key"}, nil
		}
		_, _, err := f.manager.PrepareCodexDesktop(context.Background(), f.installs[target].InstallationID)
		if !errors.Is(err, ErrPreconditionChanged) || string(mustReadFile(t, path)) != before {
			t.Fatalf("used stale key after rotation: %v", err)
		}
	}
}

func TestCodexSwitchWithEmptyWalletUsesConfiguredModels(t *testing.T) {
	f := newCatalogFixture(t)
	f.withDesktop(t)
	const target = TargetCodexDesktop
	f.manager.profiles[EnvironmentProd][TargetCodexCLI] = CodexProfile(GatewayProfile{
		Version: testProfile, BaseURL: "https://relay.example/v1", Model: "local-model", DesktopModels: []string{"local-model", "other"},
	})
	f.manager.gatewayModelIDs = func(context.Context, string, string) ([]string, error) {
		return nil, gatewaymodels.ErrInsufficientBalance
	}
	ctx := context.Background()
	plan, err := f.manager.PlanWithType(ctx, target, f.installs[target].InstallationID, PlanTypeSwitchGlobal)
	if err != nil || plan.InsufficientBalance {
		t.Fatalf("plan: %+v %v", plan, err)
	}
	if _, err := f.manager.Execute(ctx, plan.PlanID); err != nil {
		t.Fatal(err)
	}
	status, _, err := f.manager.PrepareCodexDesktop(ctx, f.installs[target].InstallationID)
	if err != nil || status != "insufficient_balance" {
		t.Fatalf("background balance = %q, %v", status, err)
	}
	models, err := decodeCodexCatalog(mustReadFile(t, f.manager.codexCatalogPath()))
	if err != nil || len(models) != 2 || models[0]["slug"] != "local-model" {
		t.Fatalf("configured models: %v %v", models, err)
	}
	f.restore(t, target)
}
