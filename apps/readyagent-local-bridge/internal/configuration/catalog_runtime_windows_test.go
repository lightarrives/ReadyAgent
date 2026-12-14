//go:build windows

package configuration

import (
	"context"
	"os"
	"testing"
	"time"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/detect"
)

// Use real local binaries, but never switch the user's provider or use a key.
func TestWindowsInstalledCodexCatalog(t *testing.T) {
	if os.Getenv("READYAGENT_RUN_CODEX_CATALOG_SMOKE") != "1" {
		t.Skip("requires both a launched Codex Desktop and a trusted standalone CLI")
	}
	home, err := os.UserHomeDir()
	if err != nil {
		t.Fatal(err)
	}
	d, err := detect.NewSystemDetector(home)
	if err != nil {
		t.Fatal(err)
	}
	m := &Manager{homeDir: t.TempDir(), now: time.Now}
	m.codexExecutables = func(ctx context.Context) ([]string, error) {
		var paths []string
		for _, target := range []string{TargetCodexCLI, TargetCodexDesktop} {
			found, err := d.TrustedExecutables(ctx, target)
			if err != nil || len(found) == 0 {
				t.Fatalf("%s not detected: %v", target, err)
			}
			paths = append(paths, found...)
		}
		return paths, nil
	}
	m.gatewayModelIDs = func(context.Context, string, string) ([]string, error) {
		return []string{"deepseek-chat", "deepseek-v4-pro"}, nil
	}
	profile := CodexProfile(GatewayProfile{BaseURL: "https://api.deepseek.com", Model: "deepseek-chat"})
	result := m.loadCodexCatalog(context.Background(), TargetCodexCLI, profile, globalManifest{}, true)
	if !result.Record.Enabled || len(result.Models) != 2 || result.Models[0] != "deepseek-flash" {
		t.Fatalf("installed Codex catalog validation failed: %d executables, models %v", len(result.Record.Validated), result.Models)
	}
}
