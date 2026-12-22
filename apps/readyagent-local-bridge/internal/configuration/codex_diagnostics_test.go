package configuration

import (
	"context"
	"errors"
	"os"
	"testing"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/gatewaymodels"
)

func TestProbeFailureDoesNotClaimRollbackIfCatalogChanged(t *testing.T) {
	f := newCatalogFixture(t)
	m := f.manager
	m.profiles[EnvironmentProd][TargetCodexCLI] = CodexProfile(f.profiles[EnvironmentProd][TargetCodexCLI])
	plan, err := m.PlanWithType(context.Background(), TargetCodexCLI, "codex-install", PlanTypeSwitchGlobal)
	if err != nil {
		t.Fatal(err)
	}
	m.probeGlobalFunc = func(context.Context, Installation) error {
		mustWriteFile(t, m.codexCatalogPath(), []byte("external change"), 0600)
		return errors.New("probe failed")
	}
	if _, err := m.Execute(context.Background(), plan.PlanID); !errors.Is(err, ErrRollbackFailed) {
		t.Fatalf("wanted rollback failure, got %v", err)
	}
	if string(mustReadFile(t, m.codexCatalogPath())) != "external change" {
		t.Fatal("overwrote another program's edit")
	}
}

func TestCodexSwitchPlanExplainsFailuresWithoutWriting(t *testing.T) {
	for _, tc := range []struct {
		want   string
		remote error
	}{
		{"CATALOG_RUNTIME_UNAVAILABLE", nil},
		{"CATALOG_ACCESS_DENIED", gatewaymodels.ErrAccessDenied},
		{"CATALOG_RESPONSE_INVALID", gatewaymodels.ErrInvalid},
		{"CATALOG_FETCH_FAILED", errors.New("private response")},
		{"CATALOG_FETCH_TIMEOUT", context.DeadlineExceeded},
		{"CATALOG_NO_MODELS", nil},
		{"CATALOG_BUNDLED_FAILED", nil},
		{"CATALOG_PARSE_FAILED", nil},
	} {
		t.Run(tc.want, func(t *testing.T) {
			f := newCatalogFixture(t)
			m := f.manager
			m.profiles[EnvironmentProd][TargetCodexCLI] = CodexProfile(f.profiles[EnvironmentProd][TargetCodexCLI])
			switch tc.want {
			case "CATALOG_RUNTIME_UNAVAILABLE":
				f.executablePaths = []string{f.home}
			case "CATALOG_NO_MODELS":
				f.relayIDs = []string{"text-embedding-3"}
			case "CATALOG_BUNDLED_FAILED":
				delete(f.binaries, f.oldPath)
			case "CATALOG_PARSE_FAILED":
				f.binaries[f.oldPath].requires = []string{"not_supported"}
			}
			m.gatewayModelIDs = func(context.Context, string, string) ([]string, error) {
				if tc.want == "CATALOG_RUNTIME_UNAVAILABLE" {
					t.Fatal("contacted provider before resolving runtime")
				}
				return f.relayIDs, tc.remote
			}
			_, err := m.PlanWithType(context.Background(), TargetCodexCLI, "codex-install", PlanTypeSwitchGlobal)
			if !errors.Is(err, ErrValidationFailed) || ValidationReason(err) != tc.want || err.Error() != tc.want {
				t.Fatalf("got %v, want only %s", err, tc.want)
			}
			for _, path := range []string{f.codexPath, m.codexCatalogPath()} {
				if _, err := os.Stat(path); !os.IsNotExist(err) {
					t.Fatal("wrote user files before validation")
				}
			}
		})
	}
}

func TestCodexProviderBootstrapAndDenied(t *testing.T) {
	f := newCatalogFixture(t)
	m := f.manager
	f.executablePaths = append(f.executablePaths, f.home)
	const target = TargetCodexCLI
	p := CodexProfile(GatewayProfile{Version: testProfile, BaseURL: "https://custom.example/v1", Model: "vendor/model", DesktopModels: []string{"vendor/model"}})
	m.profiles[EnvironmentProd][target] = p
	failure := gatewaymodels.ErrUnavailable
	m.gatewayModelIDs = func(context.Context, string, string) ([]string, error) { return nil, failure }
	f.switchTo(t, target)
	if value := codexCatalogLineValue(mustReadFile(t, f.codexPath)); value != m.codexCatalogPath() {
		t.Fatal("configured model not used")
	}
	failure = gatewaymodels.ErrAccessDenied
	f.withDesktop(t)
	_, _, err := m.PrepareCodexDesktop(context.Background(), f.installs[TargetCodexDesktop].InstallationID)
	if ValidationReason(err) != "CATALOG_ACCESS_DENIED" {
		t.Fatalf("denied reused cached catalog: %v", err)
	}
}
