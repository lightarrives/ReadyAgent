package detect

import (
	"context"
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func TestRecentCodexVersionRequiresUnchangedInstallation(t *testing.T) {
	path := filepath.Join(t.TempDir(), "codex")
	host := filepath.Join(filepath.Dir(path), codexCodeModeHostName)
	if runtime.GOOS == "windows" {
		host += ".exe"
	}
	for _, file := range []string{path, host} {
		if err := os.WriteFile(file, []byte("first"), 0700); err != nil {
			t.Fatal(err)
		}
	}
	calls := 0
	d := &Detector{probe: func(context.Context, string, Candidate) (string, error) { calls++; return "0.1.0", nil }}
	c := Candidate{RealPath: path, Source: SourceOfficial}
	for range 2 {
		if _, err := d.probeCandidate(context.Background(), TargetCodexCLI, c); err != nil {
			t.Fatal(err)
		}
	}
	if calls != 1 || d.RecentCodexVersion(path) != "0.1.0" {
		t.Fatal("duplicate --version")
	}
	if err := os.WriteFile(path, []byte("replacement"), 0700); err != nil {
		t.Fatal(err)
	}
	if d.RecentCodexVersion(path) != "" {
		t.Fatal("reused stale version")
	}
	if _, err := d.probeCandidate(context.Background(), TargetCodexCLI, c); err != nil || calls != 2 {
		t.Fatal("replacement not checked")
	}
	if err := os.Remove(host); err != nil {
		t.Fatal(err)
	}
	if d.RecentCodexVersion(path) != "" {
		t.Fatal("missing component ignored")
	}
}
