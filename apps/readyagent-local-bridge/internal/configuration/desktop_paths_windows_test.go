//go:build windows

package configuration

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestWindowsClaudeRestoreAfterFirstGatewayLaunch(t *testing.T) {
	t.Run("no library", func(t *testing.T) { checkFirstGatewayRestore(t, false) })
	t.Run("empty library", func(t *testing.T) { checkFirstGatewayRestore(t, true) })
}

func checkFirstGatewayRestore(t *testing.T, emptyLibrary bool) {
	outside := t.TempDir()
	t.Setenv("LOCALAPPDATA", outside)
	f := newDesktopPickerFixture(t)
	const target = TargetClaudeDesktop
	app := f.installs[target]
	app.Version = "19.56994.1"
	f.installs[target] = app
	f.manager.supportedVersions[target] = "19.9903.1"
	path := filepath.Join(f.manager.claudeDesktopSupportRoot(), "claude_desktop_config.json")
	requireFixturePath(t, f.home, path)
	requireFixturePath(t, f.home, f.manager.claudeDesktopHelperPath())
	if emptyLibrary {
		mustWriteFile(t, f.manager.claudeDesktopMetaPath(), []byte(`{"appliedId":"","entries":[]}`), 0600)
	}
	f.switchTo(t, target)
	// On first launch Claude itself can persist 3p after the switch, so
	// there was no explicit 1p preference for the bridge to back up.
	mustWriteFile(t, path, []byte(`{"deploymentMode":"3p","other":true}`), 0600)
	f.restore(t, target)
	var prefs map[string]any
	if err := json.Unmarshal(mustReadFile(t, path), &prefs); err != nil ||
		prefs["deploymentMode"] != "1p" || prefs["other"] != true {
		t.Fatalf("official restore left a gateway without a profile: %v, %v", prefs, err)
	}
	if entries, err := os.ReadDir(outside); err != nil || len(entries) != 0 {
		t.Fatal("Claude fixture wrote to inherited LOCALAPPDATA", err)
	}
}

// TestWindowsClaudeDesktopHelperCopiesBridge covers the credential helper
// Claude Desktop runs on Windows: a copy of the whole Bridge executable,
// which is far larger than any managed config file. The first real-machine
// switch (2026-09-10) died on the managed-file size limit before writing
// anything.
func TestWindowsClaudeDesktopHelperCopiesBridge(t *testing.T) {
	home := t.TempDir()
	t.Setenv("LOCALAPPDATA", filepath.Join(home, "AppData", "Local"))
	source := filepath.Join(home, "Program Files", "ReadyAgent", "readyagent-local-bridge.exe")
	content := bytes.Repeat([]byte("bridge-bytes-"), (maxManagedFileBytes*3)/13)
	mustWriteFile(t, source, content, 0o700)
	manager := newTestManager(t, home, source, nil, nil, nil)

	path := manager.claudeDesktopHelperPath()
	if want := filepath.Join(home, "AppData", "Local", applicationSupportID, "local-coding-tools", ClaudeDesktopHelperExecutable); path != want {
		t.Fatalf("claudeDesktopHelperPath() = %q, want %q", path, want)
	}
	if err := manager.ensureClaudeDesktopHelper(); err != nil {
		t.Fatalf("ensureClaudeDesktopHelper() first copy error = %v", err)
	}
	if got := mustReadFile(t, path); !bytes.Equal(got, content) {
		t.Fatalf("helper copy has %d bytes, want %d", len(got), len(content))
	}

	// An identical copy is left alone.
	before, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := manager.ensureClaudeDesktopHelper(); err != nil {
		t.Fatalf("ensureClaudeDesktopHelper() repeat error = %v", err)
	}
	after, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if !before.ModTime().Equal(after.ModTime()) {
		t.Fatal("an identical helper copy must not be rewritten")
	}

	// A Bridge update refreshes the copy in place.
	updated := append(append([]byte{}, content...), []byte("-v2")...)
	mustWriteFile(t, source, updated, 0o700)
	if err := manager.ensureClaudeDesktopHelper(); err != nil {
		t.Fatalf("ensureClaudeDesktopHelper() refresh error = %v", err)
	}
	if got := mustReadFile(t, path); !bytes.Equal(got, updated) {
		t.Fatalf("refreshed helper copy has %d bytes, want %d", len(got), len(updated))
	}
	entries, err := os.ReadDir(filepath.Dir(path))
	if err != nil {
		t.Fatal(err)
	}
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), ".readyagent-config-") || strings.HasPrefix(entry.Name(), ".zbswap-") {
			t.Fatalf("temporary %s left behind after the refresh", entry.Name())
		}
	}
}

func TestClaudeLanguageUsesOnlyWindowsGatewayDirectory(t *testing.T) {
	f := newDesktopPickerFixture(t)
	local := filepath.Join(f.home, "AppData", "Local")
	roaming := filepath.Join(f.home, "roaming")
	t.Setenv("APPDATA", roaming)
	f.manager.EnsureDesktopLanguage(TargetClaudeDesktop)
	f.switchTo(t, TargetClaudeDesktop)
	f.manager.EnsureDesktopLanguage(TargetClaudeDesktop)
	mustReadFile(t, filepath.Join(local, "Claude-3p", "config.json"))
	for _, root := range []string{filepath.Join(local, "Claude-Data"), filepath.Join(roaming, "Claude")} {
		if _, err := os.Stat(filepath.Join(root, "config.json")); !os.IsNotExist(err) {
			t.Fatal("touched official language", root)
		}
	}
}
