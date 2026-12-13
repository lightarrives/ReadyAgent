package claudecode

import (
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func TestOfflinePreseed(t *testing.T) {
	for _, arch := range []string{ArchARM64, ArchX64} {
		dir := t.TempDir()
		seed := filepath.Join(dir, filepath.Dir(asarRelativePath), "preseed")
		platform, _ := PlatformKey(arch)
		root, host := "rootfs.img.zst", platform+".tar.zst"
		if runtime.GOOS == "windows" {
			root, host = "rootfs.vhdx.zst", platform+".zst"
		}
		paths := []string{"claude-code/linux-" + arch + ".zst", "vm_bundle/" + root, "vm_bundle/vmlinuz.zst", "vm_bundle/initrd.zst", "claude-code/" + host}
		if runtime.GOOS != "windows" {
			paths = append(paths, "vm_bundle/initrd-micro.zst")
		}
		for _, rel := range paths {
			if HasPreseed(dir, arch) {
				t.Fatal("accepted incomplete preseed")
			}
			path := filepath.Join(seed, rel)
			if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(path, []byte("seed"), 0600); err != nil {
				t.Fatal(err)
			}
		}
		if !HasPreseed(dir, arch) || HasPreseed(dir, "unknown") {
			t.Fatal("wrong architecture selection")
		}
		if err := os.Truncate(filepath.Join(seed, "vm_bundle", root), 0); err != nil {
			t.Fatal(err)
		}
		if HasPreseed(dir, arch) {
			t.Fatal("accepted empty workspace")
		}
	}
}
