package configuration

import (
	"bytes"
	"context"
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func TestIsolatedClaudePreservesStockEntries(t *testing.T) {
	f := newDesktopPickerFixture(t)
	m := f.manager
	f.switchTo(t, TargetClaudeDesktop)
	stockIndex := m.claudeDesktopMetaPath()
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
	// Only the applied selector changes. All library entries must survive.
	index, err := decodeJSONObject(original[stockIndex])
	if err != nil {
		t.Fatal(err)
	}
	index["appliedId"] = ""
	original[stockIndex], err = encodeJSONObject(index)
	if err != nil {
		t.Fatal(err)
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
	for _, scenario := range []string{"managed", "other", "changed-after-plan", "no-manifest", "different-provider", "edited-gateway"} {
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
			if scenario == "edited-gateway" {
				config := m.claudeDesktopConfigPath()
				data, err := decodeJSONObject(mustReadFile(t, config))
				if err != nil {
					t.Fatal(err)
				}
				data["inferenceGatewayBaseUrl"] = "https://other.example.com"
				edited, err := encodeJSONObject(data)
				if err != nil {
					t.Fatal(err)
				}
				mustWriteFile(t, config, edited, 0600)
			}
			if scenario == "different-provider" {
				for _, profiles := range m.profiles {
					profile := profiles[target]
					profile.BaseURL = "https://second.example.com"
					profiles[target] = profile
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
			if scenario == "managed" || scenario == "different-provider" {
				want = "1p"
			}
			got, err := decodeJSONObject(mustReadFile(t, path))
			if err != nil || got["deploymentMode"] != want || got["preferences"].(map[string]any)["language"] != "fr" {
				t.Fatalf("unexpected legacy settings: %v", got)
			}
		})
	}
}

func TestClaudeLaunchUsesSelectedProfile(t *testing.T) {
	f := newDesktopPickerFixture(t)
	m := f.manager
	const target = TargetClaudeDesktop
	f.switchTo(t, target)
	path := filepath.Join(m.claudeDesktopSupportRoot(), "claude_desktop_config.json")
	mustWriteFile(t, path, []byte(`{"deploymentMode":"3p","other":true}`), 0600)
	m.manageClaudeUpdates = true
	check := func(want bool) {
		t.Helper()
		if localized, err := m.UseLocalizedClaude(); err != nil || localized != want {
			t.Fatalf("localized=%t want=%t err=%v", localized, want, err)
		}
	}
	check(false)
	root, err := decodeJSONObject(mustReadFile(t, path))
	if err != nil || root["deploymentMode"] != "1p" || root["other"] != true {
		t.Fatal("old stock selector was not restored safely")
	}
	for range 2 {
		f.switchTo(t, target)
		check(true)
		f.restore(t, target)
		check(false)
	}
	f.switchTo(t, target)
	mustWriteFile(t, m.claudeDesktopMetaPath(), []byte(`{"appliedId":"other"}`), 0600)
	if _, err := m.UseLocalizedClaude(); !errors.Is(err, ErrClaudeModelSetup) {
		t.Fatalf("unexpected fallback on drift: %v", err)
	}
}

func TestLegacyClaudeWithoutModeDoesNotOfferPreviousGateway(t *testing.T) {
	f := newDesktopPickerFixture(t)
	m := f.manager
	f.switchTo(t, TargetClaudeDesktop)
	stock := m.claudeDesktopMetaPath()
	m.manageClaudeUpdates = true
	if localized, err := m.UseLocalizedClaude(); err != nil || localized {
		t.Fatalf("launch: %t %v", localized, err)
	}
	index, err := decodeJSONObject(mustReadFile(t, stock))
	if err != nil || index["appliedId"] != "" || len(index["entries"].([]any)) == 0 {
		t.Fatal("expected deselected, preserved gateway")
	}
}

func TestLegacyClaudeSelectorsRollBackOnConcurrentEdit(t *testing.T) {
	f := newDesktopPickerFixture(t)
	m := f.manager
	f.switchTo(t, TargetClaudeDesktop)
	meta := m.claudeDesktopMetaPath()
	before := mustReadFile(t, meta)
	path := filepath.Join(m.claudeDesktopSupportRoot(), "claude_desktop_config.json")
	mustWriteFile(t, path, []byte(`{"deploymentMode":"3p"}`), 0600)
	m.manageClaudeUpdates = true
	changes, err := m.legacyClaudeSignIn()
	if err != nil || len(changes) != 2 {
		t.Fatal("expected both selectors")
	}
	edited := []byte(`{"deploymentMode":"3p","userEdit":true}`)
	mustWriteFile(t, path, edited, 0600)
	_, err = m.applyClaudeSelectors(changes)
	if err == nil || !bytes.Equal(mustReadFile(t, meta), before) || !bytes.Equal(mustReadFile(t, path), edited) {
		t.Fatal("partial restore or concurrent edit lost")
	}
}
