package install

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestZHMacOfflineAssessmentTimeout(t *testing.T) {
	if got := assessmentTimeout("/stage/ReadyAgent Claude.app"); got != 5*time.Minute {
		t.Fatalf("offline component timeout = %v", got)
	}
	if got := assessmentTimeout("/Applications/Claude.app"); got != 2*time.Minute {
		t.Fatalf("official app timeout = %v", got)
	}
}

func TestZHMacLaunchChecksOnlyUnchangedInstallationQuickly(t *testing.T) {
	ctx := context.Background()
	m := newComponentFixture(t, []byte("unused"), "").manager
	r := zhRelease{Platform: PlatformMacOS, Arch: "arm64", Version: "19.1.0", SHA256: strings.Repeat("a", 64)}
	base := filepath.Join(append([]string{m.homeDir}, r.parts()...)...)
	dir := filepath.Join(base, "stage")
	var full, assess, identity int
	var failAssess, failQuick, race bool
	file := func() string { return filepath.Join(r.application(dir), "Contents", "Resources", "app.asar") }
	write := func(path, content string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(content), 0600); err != nil {
			t.Fatal(err)
		}
	}
	for _, f := range []string{"claude-code/darwin-arm64.tar.zst", "claude-code/linux-arm64.zst", "vm_bundle/rootfs.img.zst", "vm_bundle/initrd.zst", "vm_bundle/initrd-micro.zst", "vm_bundle/vmlinuz.zst"} {
		write(filepath.Join(filepath.Dir(file()), "preseed", f), "seed")
	}
	write(file(), "old")
	m.bundleTools.VerifyBundle = func(context.Context, string, string) error { full++; return nil }
	m.bundleTools.AssessBundle = func(context.Context, string) error {
		assess++
		if failAssess {
			return errors.New("spctl: timeout /Users/example/Claude.app")
		}
		return nil
	}
	m.bundleTools.VerifyIdentity = func(_ context.Context, path, req string) error {
		identity++
		if path != r.application(dir) || !strings.Contains(req, "NUHSLZ4RU4") {
			t.Fatal("wrong target")
		}
		if race {
			write(file(), "changed during check")
		}
		if failQuick {
			return errPublisherMismatch
		}
		return nil
	}
	check := func(installing, success bool, wantFull, wantQuick int) {
		t.Helper()
		err := m.checkZH(ctx, r, dir, installing)
		if failAssess {
			detail := bundleFailureDetail(err)
			if !errors.Is(err, errPublisherMismatch) || !strings.Contains(detail, "spctl: timeout") || strings.Contains(detail, "example") {
				t.Fatalf("missing or unsafe assessment detail: %q", detail)
			}
		}
		if (err == nil) != success || full != wantFull || assess != wantFull || identity != wantQuick {
			t.Fatalf("result %v, checks full=%d assess=%d quick=%d", err, full, assess, identity)
		}
	}
	check(true, true, 1, 0)
	check(true, true, 2, 0) // never use a receipt shipped inside a ZIP
	if err := os.Rename(dir, filepath.Join(base, "current")); err != nil {
		t.Fatal(err)
	}
	dir = filepath.Join(base, "current")
	check(false, true, 2, 1)
	failQuick = true
	check(false, false, 2, 2)
	failQuick = false
	info, err := os.Stat(file())
	if err != nil {
		t.Fatal(err)
	}
	write(file(), "new")
	if err = os.Chtimes(file(), info.ModTime(), info.ModTime()); err != nil {
		t.Fatal(err)
	}
	failAssess = true
	check(false, false, 3, 2)
	check(false, false, 4, 2)
	failAssess = false
	check(false, true, 5, 2)
	check(false, true, 5, 3)
	race = true
	check(false, false, 5, 4)
	race = false
	check(false, true, 6, 4)
	r.SHA256 = strings.Repeat("b", 64)
	check(false, true, 7, 4)
	receipt := filepath.Join(dir, zhReceipt)
	if err = os.Remove(receipt); err != nil {
		t.Fatal(err)
	}
	check(false, true, 8, 4) // migrate an older installation once
	check(false, true, 8, 5)
	other := filepath.Join(base, "other")
	if err = os.Rename(receipt, other); err != nil {
		t.Fatal(err)
	}
	if err = os.Symlink(other, receipt); err != nil {
		t.Fatal(err)
	}
	check(false, true, 9, 5)
	check(false, true, 10, 5)
}
