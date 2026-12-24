package detect

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestSealReusesOnlySuccessfulUnchangedBundle(t *testing.T) {
	ctx := context.Background()
	path := t.TempDir()
	core := filepath.Join(path, "core")
	if err := os.WriteFile(core, []byte("old"), 0700); err != nil {
		t.Fatal(err)
	}
	calls := 0
	fail := false
	s := bundleSeal{verify: func(context.Context, string) error {
		calls++
		if fail {
			return errors.New("bad seal")
		}
		return nil
	}}
	for range 3 {
		if err := s.check(ctx, path); err != nil {
			t.Fatal(err)
		}
	}
	if calls != 1 {
		t.Fatalf("verified %d times", calls)
	}
	info, err := os.Stat(core)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(core, []byte("new"), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(core, info.ModTime(), info.ModTime()); err != nil {
		t.Fatal(err)
	}
	fail = true
	for range 2 {
		if err := s.check(ctx, path); err == nil {
			t.Fatal("trusted changed or failed bundle")
		}
	}
	fail = false
	if err := s.check(ctx, path); err != nil {
		t.Fatal(err)
	}
	s.at = time.Now().Add(-time.Minute)
	if err := s.check(ctx, path); err != nil || calls != 5 {
		t.Fatal("expired seal was reused")
	}
}

func TestDesktopBundleProbeKeepsSeparateSeals(t *testing.T) {
	calls := make(map[string]int)
	probe := desktopBundleProbe(func() BundleProber {
		seal := &bundleSeal{verify: func(_ context.Context, path string) error {
			calls[path]++
			return nil
		}}
		return BundleProber{Verify: seal.check, ReadVersion: func(string) (string, error) { return "1.2.3", nil }}
	})
	paths := map[string]string{
		TargetCodexDesktop:     t.TempDir(),
		TargetClaudeDesktop:    t.TempDir(),
		TargetWorkBuddyDesktop: t.TempDir(),
	}
	check := func(target string, want int) {
		t.Helper()
		path := paths[target]
		if _, err := probe(context.Background(), target, Candidate{RealPath: path}); err != nil || calls[path] != want {
			t.Fatalf("%s verification count %d, want %d, err=%v", target, calls[path], want, err)
		}
	}
	for range 2 {
		check(TargetCodexDesktop, 1)
		check(TargetClaudeDesktop, 1)
		check(TargetWorkBuddyDesktop, 1)
	}
	if err := os.WriteFile(filepath.Join(paths[TargetCodexDesktop], "new-resource"), []byte("change"), 0600); err != nil {
		t.Fatal(err)
	}
	check(TargetCodexDesktop, 2)
	check(TargetClaudeDesktop, 1)
	check(TargetWorkBuddyDesktop, 1)
}
