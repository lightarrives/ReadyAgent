package install

import (
	"archive/zip"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/klauspost/compress/zstd"
	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/claudecode"
)

// Only the same-version Windows edition needs a per-user cache repair. Never
// unregister a user's MSIX (which can destroy app data) to switch editions.
func (a Asset) seedWindowsClaude(mode, fromVersion string) bool {
	return mode == ModeUpgrade && a.PlatformName() == PlatformWindows &&
		a.Arch == ArchX64 && a.claudeOffline() && fromVersion == a.Version && a.Version == claudecode.WindowsSeedRelease
}

// Cache entries are fixed, publisher-pinned compressed inputs. Never extract a
// ZIP path directly, touch sessiondata, or replace a running user's live disk.
func seedVMFile(dir *os.File, archive *zip.Reader, name string, artifact claudecode.Artifact, origin string) error {
	src, err := archive.Open("app/resources/preseed/vm_bundle/" + name)
	if err != nil {
		return errArchiveInvalid
	}
	defer src.Close()
	if err := replaceCacheFile(dir, name, src, artifact.Size, artifact.Checksum); err != nil {
		return err
	}
	return replaceCacheFile(dir, "."+name+".origin", strings.NewReader(origin), int64(len(origin)), "")
}

func replaceCacheFile(dir *os.File, name string, src io.Reader, size int64, digest string) error {
	tmp, err := randomName(".readyagent-seed-")
	if err != nil {
		return err
	}
	if err := writeRegularAt(dir, tmp, src, size, 0600, digest); err != nil {
		return err
	}
	fd := int(dir.Fd())
	defer secureUnlinkAt(fd, tmp)
	if info, err := os.Lstat(filepath.Join(dir.Name(), name)); err == nil && !info.Mode().IsRegular() {
		return errUnsafePath
	} else if err != nil && !os.IsNotExist(err) {
		return err
	}
	return secureRenameAt(fd, tmp, fd, name)
}

// seedVMCLI verifies the decompressed Linux binary before writing the
// payload and completion markers. The entire MSIX was verified first.
func seedVMCLI(dir *os.File, archive *zip.Reader) error {
	const rawDigest = "ae700e8ead0ca546017716bb07d708b13647de63e0cb9218eed14f3ec59139d6"
	file, err := archive.Open("app/resources/preseed/claude-code/linux-x64.zst")
	if err != nil {
		return errArchiveInvalid
	}
	defer file.Close()
	decoder, err := zstd.NewReader(file, zstd.WithDecoderConcurrency(1), zstd.WithDecoderMaxMemory(256<<20))
	if err != nil {
		return errArchiveInvalid
	}
	defer decoder.Close()
	if err := replaceCacheFile(dir, "claude", decoder, claudecode.LinuxX64Size, rawDigest); err != nil {
		return err
	}
	payload := fmt.Sprintf(`{"sha256":%q,"size":%d}`, rawDigest, claudecode.LinuxX64Size)
	if err := replaceCacheFile(dir, ".payload", strings.NewReader(payload), int64(len(payload)), ""); err != nil {
		return err
	}
	return replaceCacheFile(dir, ".verified", strings.NewReader(claudecode.LinuxX64Checksum), 64, "")
}
