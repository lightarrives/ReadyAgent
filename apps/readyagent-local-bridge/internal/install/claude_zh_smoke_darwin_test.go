package install

import (
	"context"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/detect"
	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/operation"
)

// Use a fresh component directory. The installed official app is detected
// read-only and no desktop process is started.
func TestClaudeZHMirrorInstall(t *testing.T) {
	if os.Getenv("READYAGENT_CLAUDE_ZH_SMOKE") != "1" {
		t.Skip("opt in to download the complete mirrored Claude component")
	}
	arch := ArchARM64
	if runtime.GOARCH == "amd64" {
		arch = ArchX64
	}
	home := t.TempDir()
	d, err := detect.NewMacOSDetector(home)
	if err != nil {
		t.Fatal(err)
	}
	components := ClaudeZHComponents(home, PlatformMacOS, arch)
	if components == nil {
		t.Fatal("no Claude localization lock for this architecture")
	}
	d.SetComponents(components)
	ops := operation.NewRegistry()
	m, err := NewManager(ManagerConfig{HomeDir: home, Arch: arch, Platform: PlatformMacOS, Assets: DefaultAssets(), Detect: d.Detect, ResolveInstallation: d.ResolveInstallation, Operations: ops})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Minute)
	defer cancel()
	plan, err := m.PlanComponent(ctx, TargetClaudeDesktop, ClaudeZHComponent)
	if err != nil {
		t.Fatal(err)
	}
	if plan.DownloadHost != toolMirrorHost || plan.Source != SourceKindReadyAgentPackage {
		t.Fatal("unexpected download source")
	}
	t.Logf("host=%s version=%s size=%d sha256=%s", plan.DownloadHost, plan.Version, plan.DownloadSizeBytes, plan.SHA256)
	op, err := m.Execute(ctx, plan.PlanID)
	if err != nil {
		t.Fatal(err)
	}
	final, err := ops.Wait(ctx, op.OperationID)
	if err != nil || final.State != operation.StateSucceeded {
		t.Fatalf("install: %s %s %s %v", final.State, final.Stage, describeCode(final.ErrorCode), err)
	}
	path, err := m.ClaudeZHApplication(ctx, plan.Version)
	if err != nil || !strings.HasPrefix(path, home+string(filepath.Separator)) || filepath.Base(path) != "ReadyAgent Claude.app" {
		t.Fatalf("failed to resolve signed installation: %v", err)
	}
	if _, err = m.PlanComponent(ctx, TargetClaudeDesktop, ClaudeZHComponent); !isCode(err, "LCT-CLAUDE_DESKTOP-INSTALL-ALREADY_INSTALLED") {
		t.Fatalf("expected installed component, got %v", err)
	}
}
