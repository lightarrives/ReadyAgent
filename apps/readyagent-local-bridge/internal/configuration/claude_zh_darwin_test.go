package configuration

import (
	"bytes"
	"context"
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
