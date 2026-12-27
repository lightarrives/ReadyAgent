package configuration

import (
	"os"
	"path/filepath"
	"testing"
)

func TestDesktopPickerIsolatesWindowsProfiles(t *testing.T) {
	outside := t.TempDir()
	for _, key := range []string{"APPDATA", "LOCALAPPDATA"} {
		t.Setenv(key, outside)
	}
	f := newDesktopPickerFixture(t)
	f.switchTo(t, TargetCodexDesktop)
	f.manager.EnsureDesktopLanguage(TargetCodexDesktop)
	mustReadFile(t, filepath.Join(f.home, "AppData", "Roaming", "Codex", "web", "Codex", "statsig-state.json"))
	if entries, err := os.ReadDir(outside); err != nil || len(entries) != 0 {
		t.Fatal("desktop fixture accessed the inherited profile", err)
	}
}

func TestCodexWindowsProfileLockAndRedirect(t *testing.T) {
	f, path, _ := localeFixture(t)
	m := f.manager
	redirected := filepath.Join(localAppData(m.homeDir), "Packages", "OpenAI.Codex_2p2nqsd0c76g0", "LocalCache", "Roaming", "Codex")
	if err := os.MkdirAll(redirected, 0700); err != nil {
		t.Fatal(err)
	}
	if m.codexLocaleRoot() != filepath.Join(redirected, "web", "Codex") {
		t.Fatal("ignored MSIX redirected profile")
	}
	normal := filepath.Dir(path)
	if err := os.MkdirAll(normal, 0700); err != nil {
		t.Fatal(err)
	}
	if m.codexLocaleRoot() != normal {
		t.Fatal("unexpected MSIX profile when roaming exists")
	}
	lock := filepath.Join(normal, "SingletonLock")
	handle, err := os.Create(lock)
	if err != nil {
		t.Fatal(err)
	}
	live := codexProfileBusy(normal)
	if err = handle.Close(); err != nil {
		t.Fatal(err)
	}
	if !live || codexProfileBusy(normal) {
		t.Fatal("failed to distinguish active and abandoned lock")
	}
	if _, err = os.Stat(lock); err != nil {
		t.Fatal("browser lock removed", err)
	}
}

func TestCodexWindowsOwlOfflineProfile(t *testing.T) {
	f, _, _ := localeFixture(t)
	m := f.manager
	outer := filepath.Join(os.Getenv("APPDATA"), "Codex")
	web := filepath.Join(outer, "web", "Codex")
	if m.codexLocaleRoot() != web {
		t.Fatal("fresh install did not target Owl")
	}
	if err := os.MkdirAll(filepath.Join(outer, "Local Storage", "leveldb"), 0700); err != nil {
		t.Fatal(err)
	}
	if m.codexLocaleRoot() != outer {
		t.Fatal("lost existing Electron profile")
	}
	if err := os.MkdirAll(web, 0700); err != nil {
		t.Fatal(err)
	}
	if m.codexLocaleRoot() != web {
		t.Fatal("stale Electron profile masks upgraded Owl profile")
	}
	lock, err := os.Create(filepath.Join(web, "lockfile"))
	if err != nil {
		t.Fatal(err)
	}
	defer lock.Close()
	m.EnsureDesktopLanguage(TargetCodexDesktop)
	state := filepath.Join(web, "statsig-state.json")
	if _, err = os.Stat(state); !os.IsNotExist(err) {
		t.Fatal("wrote to active Owl profile")
	}
	if err = lock.Close(); err != nil {
		t.Fatal(err)
	}
	m.EnsureDesktopLanguage(TargetCodexDesktop)
	mustReadFile(t, state)
	mustReadFile(t, filepath.Join(web, "Default", "Local Storage", "leveldb", "CURRENT"))
	if _, err = os.Stat(filepath.Join(outer, "statsig-state.json")); !os.IsNotExist(err) {
		t.Fatal("wrote cache outside Owl profile")
	}
}
