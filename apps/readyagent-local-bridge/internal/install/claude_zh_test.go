package install

import (
	"archive/zip"
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/claudecode"
	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/detect"
	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/operation"
)

func TestZHReleaseSelection(t *testing.T) {
	var published []zhRelease
	if err := json.Unmarshal(zhLock, &published); err != nil {
		t.Fatal(err)
	}
	for _, r := range published {
		if got, ok := readZH(zhLock, r.Platform, r.Arch); !ok || got != r {
			t.Fatal("invalid release lock")
		}
	}
	r := zhRelease{Version: "19.56994.1", Platform: "windows", Arch: "x64", SHA256: digestOf([]byte("zip")), Size: 3}
	lock := func(releases ...zhRelease) []byte { b, _ := json.Marshal(releases); return b }
	if _, ok := readZH(lock(r), "windows", "x64"); ok {
		t.Fatal("unsigned Windows package accepted")
	}
	r.Signer = "Acme"
	r.Inventory = digestOf([]byte("files"))
	if _, ok := readZH(lock(r), "windows", "x64"); !ok {
		t.Fatal("missing Windows package")
	}
	if _, ok := readZH(lock(r, r), "windows", "x64"); ok {
		t.Fatal("duplicate")
	}
	if _, ok := readZH(lock(r), "macos", "x64"); ok {
		t.Fatal("cross-platform install")
	}
	r.Version = "../1"
	if _, ok := readZH(lock(r), "windows", "x64"); ok {
		t.Fatal("path traversal")
	}
}

func TestZHZipAndInventory(t *testing.T) {
	ctx := context.Background()
	for _, name := range []string{"../extra", "app/../outside", "app/c:stream", "app/a\\b", "app/ClaudeZH.exe"} {
		t.Run(name, func(t *testing.T) {
			dir := t.TempDir()
			path := filepath.Join(dir, "test.zip")
			f, err := os.Create(path)
			if err != nil {
				t.Fatal(err)
			}
			z := zip.NewWriter(f)
			contents := []byte("verified")
			inventory, _ := json.Marshal(map[string]string{name: digestOf(contents)})
			for n, data := range map[string][]byte{name: contents, "inventory.json": inventory} {
				w, err := z.Create(n)
				if err != nil {
					t.Fatal(err)
				}
				if _, err = w.Write(data); err != nil {
					t.Fatal(err)
				}
			}
			if err = errors.Join(z.Close(), f.Close()); err != nil {
				t.Fatal(err)
			}
			err = extractZHWindows(path, dir)
			if name != "app/ClaudeZH.exe" {
				if err == nil {
					t.Fatal("unsafe entry accepted")
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			if err = verifyZHFiles(ctx, dir, digestOf(inventory)); err != nil {
				t.Fatal(err)
			}
			if err = os.WriteFile(filepath.Join(dir, name), []byte("tampered"), 0600); err != nil {
				t.Fatal(err)
			}
			if verifyZHFiles(ctx, dir, digestOf(inventory)) == nil {
				t.Fatal("modified application accepted")
			}
		})
	}
}

func TestZHManagedProvisionAndUpgrade(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("uses macOS detection fixture")
	}
	f := newComponentFixture(t, []byte("unused"), "")
	m := f.manager
	m.freeBytes = func(string) (uint64, error) { return 64 << 30, nil }
	old := zhLock
	t.Cleanup(func() { zhLock = old })
	ctx := context.Background()
	var reject, running bool
	m.bundleTools.BundleInUse = func(string) (bool, error) { return running, nil }
	m.bundleTools.VerifyBundle = func(_ context.Context, path, req string) error {
		if reject || !strings.Contains(req, "com.lightarrives.readyagent.claudezh") {
			return errPublisherMismatch
		}
		return nil
	}
	m.bundleTools.VerifyIdentity = m.bundleTools.VerifyBundle
	m.bundleTools.AssessBundle = func(context.Context, string) error { return nil }
	m.bundleTools.ExtractZip = func(_ context.Context, _, dir string) error {
		for _, file := range []string{"claude-code/darwin-arm64.tar.zst", "claude-code/linux-arm64.zst", "vm_bundle/rootfs.img.zst", "vm_bundle/initrd.zst", "vm_bundle/initrd-micro.zst", "vm_bundle/vmlinuz.zst"} {
			path := filepath.Join(dir, "ReadyAgent Claude.app/Contents/Resources/preseed", file)
			if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
				return err
			}
			if err := os.WriteFile(path, []byte("seed"), 0600); err != nil {
				return err
			}
		}
		return nil
	}
	deploy := func(version string, want bool) {
		data := []byte(version)
		r := zhRelease{Platform: m.platform, Arch: m.arch, Version: version, Size: int64(len(data)), SHA256: digestOf(data)}
		zhLock, _ = json.Marshal([]zhRelease{r})
		reporter := ClaudeZHComponents(m.homeDir, m.platform, m.arch)
		if reporter == nil {
			t.Fatalf("rejected pin: %+v", r)
		}
		f.detector.SetComponents(reporter)
		if got := reporter(ctx, TargetCodexDesktop, detect.Candidate{}); got != nil {
			t.Fatal("affected Codex")
		}
		dir := filepath.Join(append([]string{m.homeDir}, r.parts()...)...)
		if err := os.MkdirAll(dir, 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, r.SHA256+".zip"), data, 0600); err != nil {
			t.Fatal(err)
		}
		plan, err := m.PlanComponent(ctx, TargetClaudeDesktop, ClaudeZHComponent)
		if running {
			if err == nil {
				t.Fatal("running replacement was planned")
			}
			return
		}
		if err != nil {
			t.Fatal(err)
		}
		op, err := m.Execute(ctx, plan.PlanID)
		if err != nil {
			t.Fatal(err)
		}
		c, cancel := context.WithTimeout(ctx, 10*time.Second)
		defer cancel()
		final, err := f.registry.Wait(c, op.OperationID)
		if err != nil || (final.State == operation.StateSucceeded) != want {
			t.Fatalf("final %v %s %v", final.State, describeCode(final.ErrorCode), err)
		}
		if !want {
			return
		}
		if r.state(m.homeDir) != claudecode.StatePresent {
			t.Fatal("component not ready")
		}
		app, err := m.ClaudeZHApplication(ctx)
		if err != nil || !strings.HasSuffix(app, "ReadyAgent Claude.app") {
			t.Fatal(err, app)
		}
		if _, err = m.PlanComponent(ctx, TargetClaudeDesktop, ClaudeZHComponent); err == nil {
			t.Fatal("duplicate download")
		}
		got := reporter(ctx, TargetClaudeDesktop, detect.Candidate{Version: "999.1.1"})
		if len(got) != 1 || got[0].ID != ClaudeZHComponent || got[0].Version != version || !got[0].OfflineReady {
			t.Fatalf("stock upgrade changed the managed component: %+v", got)
		}
	}
	// Install even if the signed original is already newer than the component.
	resolve := m.resolveInstallation
	m.resolveInstallation = func(ctx context.Context, target, id string) (detect.ResolvedInstallation, error) {
		installed, err := resolve(ctx, target, id)
		installed.Version = "999.1.1"
		return installed, err
	}
	deploy("19.56994.1", true)
	valid := zhLock
	reject = true
	deploy("19.56994.2", false)
	reject = false
	running = true
	deploy("19.56994.2", false)
	running = false
	zhLock = valid
	if _, err := m.ClaudeZHApplication(ctx); err != nil {
		t.Fatal("previous release lost", err)
	}
	deploy("19.56994.2", true)
}

func TestZHOfflineDoesNotReinstallOrOutrunPinnedBase(t *testing.T) {
	state := detect.State{InstalledVersion: "19.1.0", Components: []detect.Component{{ID: ClaudeZHComponent, Version: "19.2.0", State: claudecode.StateMissing}}}
	for version, want := range map[string]bool{"19.1.0": false, "19.2.0": true, "19.3.0": false} {
		if needsUpgrade(Asset{TargetID: TargetClaudeDesktop, Version: version}, state) != want {
			t.Fatalf("vendor upgrade %s", version)
		}
	}
}

func TestZHMacWorkspaceDiskBudget(t *testing.T) {
	home := t.TempDir()
	r := zhRelease{Platform: PlatformMacOS, Size: 2 << 30, ExpandedSize: 3 << 30, RootFSSize: 100}
	if got := r.diskBudget(home); got < 17<<30 {
		t.Fatalf("new workspace budget %d", got)
	}
	dir := filepath.Join(home, "Library", "Application Support", "ReadyAgent Claude-3p", "vm_bundles", "claudevm.bundle")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	seed := filepath.Join(dir, "rootfs.img.zst")
	if err := os.WriteFile(seed, make([]byte, r.RootFSSize), 0600); err != nil {
		t.Fatal(err)
	}
	if got := r.diskBudget(home); got < 17<<30 {
		t.Fatalf("compressed image alone should not skip disk requirement: %d", got)
	}
	if runtime.GOOS != "darwin" {
		return // Only create a sparse image on the target filesystem.
	}
	disk := filepath.Join(dir, "rootfs.img")
	if err := os.WriteFile(disk, nil, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Truncate(disk, 10<<30); err != nil {
		t.Fatal(err)
	}
	if got := r.diskBudget(home); got != 7<<30 {
		t.Fatalf("existing workspace budget %d", got)
	}
	r.RootFSSize++
	if got := r.diskBudget(home); got < 17<<30 {
		t.Fatalf("different workspace budget %d", got)
	}
	r.RootFSSize = 0
	if got := r.diskBudget(home); got != 16<<30 {
		t.Fatalf("legacy manifest budget %d", got)
	}
}

// Also runnable on a Mac. The launcher must be checked against the embedded
// inventory pin even on a cache hit. Only the full pass reads VM contents.
func TestZHWindowsPinnedLauncher(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	r := zhRelease{Platform: PlatformWindows, Arch: "x64"}
	launcher := r.application(dir)
	vm := filepath.Join(dir, "app", "resources", "preseed", "vm_bundle", "rootfs.vhdx.zst")
	if err := os.MkdirAll(filepath.Dir(vm), 0700); err != nil {
		t.Fatal(err)
	}
	write := func(path, data string) {
		t.Helper()
		if err := os.WriteFile(path, []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
	}
	inventory := func(exe string) string {
		b, err := json.Marshal(map[string]string{
			"app/ClaudeZH.exe": digestOf([]byte(exe)),
			"app/resources/preseed/vm_bundle/rootfs.vhdx.zst": digestOf([]byte("seed")),
		})
		if err != nil {
			t.Fatal(err)
		}
		write(filepath.Join(dir, "inventory.json"), string(b))
		return digestOf(b)
	}
	write(launcher, "signed")
	write(vm, "seed")
	r.Inventory = inventory("signed")
	if verifyZHLauncher(ctx, dir, r) != nil || verifyZHFiles(ctx, dir, r.Inventory) != nil {
		t.Fatal("valid release rejected")
	}
	// Exercise the inner checks independently. The outer tree guard must
	// invalidate the receipt on any such modification.
	write(vm, "evil")
	if verifyZHLauncher(ctx, dir, r) != nil || verifyZHFiles(ctx, dir, r.Inventory) == nil {
		t.Fatal("fast/full scope mismatch")
	}
	write(launcher, "forged")
	if verifyZHLauncher(ctx, dir, r) == nil {
		t.Fatal("changed launcher accepted")
	}
	inventory("forged")
	if verifyZHLauncher(ctx, dir, r) == nil {
		t.Fatal("substituted inventory accepted")
	}
	canceled, cancel := context.WithCancel(ctx)
	cancel()
	r.Inventory = inventory("forged")
	if !errors.Is(verifyZHLauncher(canceled, dir, r), context.Canceled) {
		t.Fatal("ignored cancellation")
	}
}
