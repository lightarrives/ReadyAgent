package configuration

import (
	"bytes"
	"context"
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func TestIsolatedClaudeDoesNotChangeStockLibrary(t *testing.T) {
	f := newDesktopPickerFixture(t)
	m := f.manager
	f.switchTo(t, TargetClaudeDesktop)
	original := map[string][]byte{}
	for _, p := range []string{m.claudeDesktopConfigPath(), m.claudeDesktopMetaPath(), m.globalManifestPath(TargetClaudeDesktop), m.claudeDesktopHelperPath()} {
		original[p] = mustReadFile(t, p)
	}
	cli := m.globalManifestPath(TargetClaudeCLI)
	m.manageClaudeUpdates = true
	if filepath.Base(m.claudeDesktopSupportRoot()) != "ReadyAgent Claude-3p" || cli != m.globalManifestPath(TargetClaudeCLI) {
		t.Fatal("wrong data scope")
	}
	m.EnsureDesktopLanguage(TargetClaudeDesktop)
	if _, err := os.Stat(filepath.Join(m.homeDir, "Library", "Application Support", "Claude-3p", "config.json")); !os.IsNotExist(err) {
		t.Fatal("modified official language")
	}
	if err := m.initializeLocalizedClaude(context.Background(), "claude-desktop-install"); err != nil {
		t.Fatal(err)
	}
	for _, p := range []string{m.claudeDesktopConfigPath(), m.claudeDesktopMetaPath(), m.globalManifestPath(TargetClaudeDesktop), m.claudeDesktopHelperPath()} {
		if _, shared := original[p]; shared {
			t.Fatalf("shared path %s", p)
		}
		mustReadFile(t, p)
	}
	f.restore(t, TargetClaudeDesktop)
	m.InitializeLocalizedClaude(context.Background(), "claude-desktop-install")
	if _, err := os.Stat(m.claudeDesktopConfigPath()); !os.IsNotExist(err) {
		t.Fatal("restore reverted by migration")
	}
	for p, data := range original {
		if !bytes.Equal(data, mustReadFile(t, p)) {
			t.Fatalf("changed official state %s", p)
		}
	}
}

func TestLocalizedMigrationIgnoresDriftedStock(t *testing.T) {
	f := newDesktopPickerFixture(t)
	m := f.manager
	f.switchTo(t, TargetClaudeDesktop)
	if err := os.WriteFile(m.claudeDesktopMetaPath(), []byte(`{"appliedId":"other"}`), 0600); err != nil {
		t.Fatal(err)
	}
	m.manageClaudeUpdates = true
	if err := m.initializeLocalizedClaude(context.Background(), "claude-desktop-install"); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(m.claudeDesktopConfigPath()); !os.IsNotExist(err) {
		t.Fatal("imported a deselected provider")
	}
}

func TestLocalizedClaudeRestoreLegacyMode(t *testing.T) {
	for _, scenario := range []string{"managed", "other", "changed-after-plan", "no-manifest"} {
		t.Run(scenario, func(t *testing.T) {
			const target = TargetClaudeDesktop
			f := newDesktopPickerFixture(t)
			m := f.manager
			f.switchTo(t, target)
			path := filepath.Join(m.claudeDesktopSupportRoot(), "claude_desktop_config.json")
			mustWriteFile(t, path, []byte(`{"deploymentMode":"3p","preferences":{"language":"fr"}}`), 0600)
			meta := m.claudeDesktopMetaPath()
			if scenario == "other" {
				mustWriteFile(t, meta, []byte(`{"appliedId":"other"}`), 0600)
			}
			if scenario == "no-manifest" {
				if err := os.Remove(m.globalManifestPath(target)); err != nil {
					t.Fatal(err)
				}
			}
			m.manageClaudeUpdates = true
			f.switchTo(t, target)
			ctx := context.Background()
			plan, err := m.PlanWithType(ctx, target, "", PlanTypeRestoreGlobal)
			if err != nil {
				t.Fatal(err)
			}
			if scenario == "changed-after-plan" {
				mustWriteFile(t, meta, []byte(`{"appliedId":"other"}`), 0600)
			}
			_, err = m.Execute(ctx, plan.PlanID)
			if scenario == "changed-after-plan" {
				if !errors.Is(err, ErrPreconditionChanged) {
					t.Fatalf("expected conflict, got %v", err)
				}
			} else if err != nil {
				t.Fatal(err)
			}
			want := "3p"
			if scenario == "managed" {
				want = "1p"
			}
			got, err := decodeJSONObject(mustReadFile(t, path))
			if err != nil || got["deploymentMode"] != want || got["preferences"].(map[string]any)["language"] != "fr" {
				t.Fatalf("unexpected legacy settings: %v", got)
			}
		})
	}
}
