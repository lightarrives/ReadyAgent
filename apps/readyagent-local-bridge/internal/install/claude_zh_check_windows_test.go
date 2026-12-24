package install

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// Exercise native file IDs, ChangeTime, receipt replacement and the move from
// staging to current. The signer is counted so the test needs no certificate.
func TestZHWindowsLaunchCache(t *testing.T) {
	ctx := context.Background()
	m := &Manager{homeDir: t.TempDir()}
	r := zhRelease{Platform: PlatformWindows, Arch: "x64", Version: "19.1.0", Signer: "Test", SHA256: digestOf([]byte("zip"))}
	base := filepath.Join(append([]string{m.homeDir}, r.parts()...)...)
	dir := filepath.Join(base, "stage")
	const asset = "app/resources/app.asar"
	write := func(name, value string) {
		t.Helper()
		path := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(value), 0600); err != nil {
			t.Fatal(err)
		}
	}
	files := map[string]string{}
	for _, name := range []string{"app/ClaudeZH.exe", asset, "app/resources/preseed/claude-code/win32-x64.zst", "app/resources/preseed/claude-code/linux-x64.zst", "app/resources/preseed/vm_bundle/rootfs.vhdx.zst", "app/resources/preseed/vm_bundle/vmlinuz.zst", "app/resources/preseed/vm_bundle/initrd.zst"} {
		write(name, "data")
		files[name] = digestOf([]byte("data"))
	}
	b, err := json.Marshal(files)
	if err != nil {
		t.Fatal(err)
	}
	r.Inventory = digestOf(b)
	write("inventory.json", string(b))
	full := 0
	var reject, race bool
	m.bundleTools.VerifyBundle = func(_ context.Context, path, signer string) error {
		full++
		if path != r.application(dir) || signer != r.Signer {
			t.Fatal("wrong signer or path")
		}
		if reject {
			return errPublisherMismatch
		}
		if race {
			write(asset, "race")
		}
		return nil
	}
	m.bundleTools.AssessBundle = func(context.Context, string) error { return nil }
	check := func(install, success bool, n int) {
		t.Helper()
		if err := m.checkZH(ctx, r, dir, install); (err == nil) != success || full != n {
			t.Fatalf("err=%v, Authenticode calls=%d, want %d", err, full, n)
		}
	}
	check(true, true, 1)
	check(true, true, 2)
	if err := os.Rename(dir, filepath.Join(base, "current")); err != nil {
		t.Fatal(err)
	}
	dir = filepath.Join(base, "current")
	check(false, true, 2)
	check(false, true, 2)
	write(zhReceipt, "broken")
	reject = true
	check(false, false, 3)
	check(false, false, 4)
	reject = false
	check(false, true, 5)
	check(false, true, 5)
	r.Signer = "Another"
	check(false, true, 6)
	file := filepath.Join(dir, asset)
	info, err := os.Stat(file)
	if err != nil {
		t.Fatal(err)
	}
	time.Sleep(20 * time.Millisecond)
	write(asset, "evil")
	if err := os.Chtimes(file, info.ModTime(), info.ModTime()); err != nil {
		t.Fatal(err)
	}
	check(false, false, 6)
	write(asset, "data")
	check(false, true, 7)
	if err := os.Remove(filepath.Join(dir, zhReceipt)); err != nil {
		t.Fatal(err)
	}
	race = true
	check(false, false, 8)
	race = false
	write(asset, "data")
	check(false, true, 9)
	check(false, true, 9)
	write("app/extra.dll", "extra")
	check(false, false, 9)
}
