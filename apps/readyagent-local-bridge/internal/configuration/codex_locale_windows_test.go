package configuration

import (
	"os"
	"path/filepath"
	"testing"
)

func TestCodexWindowsProfileLockAndRedirect(t *testing.T) {
	f, path, _ := localeFixture(t)
	m := f.manager
	redirected := filepath.Join(localAppData(m.homeDir), "Packages", "OpenAI.Codex_2p2nqsd0c76g0", "LocalCache", "Roaming", "Codex")
	if err := os.MkdirAll(redirected, 0700); err != nil {
		t.Fatal(err)
	}
	if m.codexLocaleRoot() != redirected {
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
