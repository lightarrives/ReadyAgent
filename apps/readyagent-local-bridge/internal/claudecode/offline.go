package claudecode

import (
	"os"
	"path/filepath"
)

// Offline installers carry the compressed workspace and CLI in the signed
// application's resources. Claude expands them on first launch. Do not force
// a second network installation just because the per-user cache is empty.
func HasPreseed(bundlePath, arch string) bool {
	platform, ok := PlatformKey(arch)
	if !ok || !filepath.IsAbs(bundlePath) {
		return false
	}
	seed := filepath.Join(bundlePath, filepath.Dir(asarRelativePath), "preseed")
	host := platform + ".tar.zst"
	root := "rootfs.img.zst"
	if platform == "win32-x64" || platform == "win32-arm64" {
		host = platform + ".zst"
		root = "rootfs.vhdx.zst"
	} else if !regularSize(filepath.Join(seed, "vm_bundle", "initrd-micro.zst"), 0) {
		return false
	}
	if !regularSize(filepath.Join(seed, "claude-code", host), 0) ||
		!regularSize(filepath.Join(seed, "claude-code", "linux-"+arch+".zst"), 0) {
		return false
	}
	for _, name := range []string{root, "vmlinuz.zst", "initrd.zst"} {
		if !regularSize(filepath.Join(seed, "vm_bundle", name), 0) {
			return false
		}
	}
	return true
}

func regularSize(path string, size int64) bool {
	info, err := os.Lstat(path)
	return err == nil && info.Mode().IsRegular() && info.Size() > 0 && (size == 0 || info.Size() == size)
}

// Windows won't register two MSIXs with the same identity. The per-user
// repair copies only the publisher's compressed VM cache, never a user's VM.
// Values are from the workspace manifest of this specific desktop release.
const OfflineHostVersion = "2.1.345"
const WindowsSeedRelease = "19.9903.1"
const WorkspaceOrigin = "369dcc93de0d79c69b486e0950ce5949f1a9076a"

var WindowsVMFiles = map[string]Artifact{
	"rootfs.vhdx.zst": {Size: 1426931832, Checksum: "e60949f3482f49bada37ef277368ff3450824f5f9fb3fee7311d9ccdd6ae8804"},
	"vmlinuz.zst":     {Size: 14809069, Checksum: "586266512091f17cb49552d0fb72603b310e1b851b0acd80f68ee855ddb31025"},
	"initrd.zst":      {Size: 28023340, Checksum: "9980e2f83401f300a9b53fde0ea4f78e4184100564946278daa00363bf8fcaff"},
}

// Cowork runs its own Linux CLI inside the workspace in addition to
// the macOS or Windows host. A valid host alone does not cover this target.
const LinuxX64Checksum = "6a14abf06806ea602b4c4d21f876d2c3cb5af0f8e1959b9e53db774283db6e5c"
const LinuxX64Size = 303960936

func VMCLIDirParts() []string {
	parts := StorageDirParts()
	return append(parts[:len(parts)-1], "claude-code-vm", OfflineHostVersion)
}

func VMCLIReady(home, arch string) bool {
	dir := filepath.Join(append([]string{home}, VMCLIDirParts()...)...)
	hash, size := LinuxX64Checksum, int64(LinuxX64Size)
	if arch == ArchARM64 {
		hash, size = "d93afa15236be5901ac798ba8f4ca13b173cfb00b791386c0dad0146942ef92e", 325969664
	}
	return regularSize(filepath.Join(dir, "claude"), size) && verifiedMatches(filepath.Join(dir, verifiedName), hash)
}

func WindowsVMDirParts() []string {
	return []string{"AppData", "Local", "Claude-3p", "vm_bundles", "claudevm.bundle"}
}

// A standard edition that has already downloaded this release's workspace
// and host needs no repair. Only trust cache markers for matching resources.
func CachedWorkspace(home, arch, hostVersion string) bool {
	if hostVersion != OfflineHostVersion || !filepath.IsAbs(home) || !VMCLIReady(home, arch) {
		return false
	}
	platform, _ := PlatformKey(arch)
	dir := filepath.Join(home, "Library", "Application Support", "Claude-3p", "vm_bundles", "claudevm.bundle")
	var files map[string]Artifact
	switch platform {
	case "win32-x64":
		dir = filepath.Join(append([]string{home}, WindowsVMDirParts()...)...)
		files = WindowsVMFiles
	case "darwin-arm64":
		files = map[string]Artifact{"rootfs.img.zst": {Size: 1358292842}, "vmlinuz.zst": {Size: 15111617}, "initrd.zst": {Size: 27975989}, "initrd-micro.zst": {Size: 1653564}}
	case "darwin-x64":
		files = map[string]Artifact{"rootfs.img.zst": {Size: 1426834469}, "vmlinuz.zst": {Size: 14809069}, "initrd.zst": {Size: 28023340}, "initrd-micro.zst": {Size: 1740547}}
	default:
		return false
	}
	for name, a := range files {
		marker := filepath.Join(dir, "."+name+".origin")
		if !regularSize(filepath.Join(dir, name), a.Size) || !regularSize(marker, int64(len(WorkspaceOrigin))) {
			return false
		}
		if data, err := os.ReadFile(marker); err != nil || string(data) != WorkspaceOrigin {
			return false
		}
	}
	return true
}
