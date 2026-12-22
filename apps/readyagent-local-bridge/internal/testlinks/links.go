// Package testlinks creates directory links for filesystem tests.
package testlinks

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

// Some Windows runners only allow junction creation in the parent shell.
// test_links_windows.ps1 prepares one real junction per test in that case.
func Target(t *testing.T) string {
	t.Helper()
	if root := os.Getenv("READYAGENT_TEST_JUNCTIONS"); runtime.GOOS == "windows" && root != "" {
		return filepath.Join(root, t.Name(), "outside")
	}
	return t.TempDir()
}

// Create links a test directory to the path returned by Target.
func Create(target, link string) error {
	if runtime.GOOS != "windows" {
		return os.Symlink(target, link)
	}
	if os.Getenv("READYAGENT_TEST_JUNCTIONS") != "" {
		prepared := filepath.Join(filepath.Dir(target), "junction")
		if dest, err := os.Readlink(prepared); err != nil || !strings.EqualFold(dest, target) {
			return fmt.Errorf("invalid test junction %q: target %q, error %v", prepared, dest, err)
		}
		return os.Rename(prepared, link)
	}
	// Windows junctions exercise the same reparse-point checks without
	// requiring Developer Mode or symbolic link privileges.
	ps := filepath.Join(os.Getenv("SystemRoot"), "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
	cmd := exec.Command(ps, "-NoProfile", "-NonInteractive", "-Command",
		`New-Item -ItemType Junction -Path $env:TEST_LINK -Target $env:TEST_TARGET -ErrorAction Stop | Out-Null`)
	cmd.Env = append(os.Environ(), "TEST_LINK="+link, "TEST_TARGET="+target)
	if out, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("create test junction (try test_links_windows.ps1): %w: %s", err, out)
	}
	return nil
}
