package detect

import (
	"context"
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func TestCodexCatalogRuntimeMatchesRegisteredPackage(t *testing.T) {
	root, cache := t.TempDir(), t.TempDir()
	write := func(path, content string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(content), 0600); err != nil {
			t.Fatal(err)
		}
	}
	write(filepath.Join(root, "app", "resources", "codex.exe"), "current")
	bin := filepath.Join(cache, "OpenAI", "Codex", "bin")
	write(filepath.Join(bin, "older", "codex.exe"), "expired")
	checkTrusted := func(want string) {
		t.Helper()
		if runtime.GOOS != "windows" {
			return
		}
		t.Setenv("LOCALAPPDATA", cache)
		d := Detector{discover: func(context.Context, string) ([]Candidate, error) {
			return []Candidate{{RealPath: root, Source: SourceOfficial}, {RealPath: "untrusted", Source: SourceUnknown}}, nil
		}}
		got, err := d.TrustedExecutables(context.Background(), TargetCodexDesktop)
		if err != nil || len(got) != 1 || got[0] != want {
			t.Fatalf("catalog paths = %v, %v, want [%s]", got, err, want)
		}
	}
	checkTrusted(root)
	if path, ok := CodexCatalogRuntime(root, cache); ok {
		t.Fatalf("picked stale executable %q", path)
	}
	current := filepath.Join(bin, "release", "codex.exe")
	write(current, "current")
	checkTrusted(current)
	if path, ok := CodexCatalogRuntime(root, cache); !ok || path != current {
		t.Fatalf("expected %q, got %q", current, path)
	}
}
