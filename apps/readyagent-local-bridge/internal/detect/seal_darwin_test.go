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
