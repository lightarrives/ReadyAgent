package install

import (
	"context"
	"crypto/sha256"
	"fmt"
	"os"
	"path/filepath"
	"syscall"
	"time"
	"unsafe"
)

func privateZHReceipt(f *os.File, _ os.FileInfo) bool {
	var info syscall.ByHandleFileInformation
	return syscall.GetFileInformationByHandle(syscall.Handle(f.Fd()), &info) == nil &&
		info.NumberOfLinks == 1 && info.FileAttributes&syscall.FILE_ATTRIBUTE_REPARSE_POINT == 0
}

var zhGetFileInfo = modKernel32.NewProc("GetFileInformationByHandleEx")

// Read metadata from the same no-follow handle. ChangeTime also tracks
// replacements that preserve LastWriteTime. LastAccessTime changes on reads.
func zhFileIdentity(path string, directory bool) ([7]uint64, error) {
	var id [7]uint64
	const readAttributes = 0x80
	// The staging path plus nested Electron resources may exceed MAX_PATH.
	if len(filepath.VolumeName(path)) == 2 && filepath.IsAbs(path) {
		path = `\\?\` + path
	}
	fd, err := createHandle(path, readAttributes, syscall.OPEN_EXISTING, fileFlagBackupSemantics)
	if err != nil {
		return id, err
	}
	defer secureClose(fd)
	var info syscall.ByHandleFileInformation
	if err := syscall.GetFileInformationByHandle(syscall.Handle(fd), &info); err != nil {
		return id, err
	}
	if info.FileAttributes&syscall.FILE_ATTRIBUTE_REPARSE_POINT != 0 ||
		(info.FileAttributes&syscall.FILE_ATTRIBUTE_DIRECTORY != 0) != directory ||
		(!directory && info.NumberOfLinks != 1) {
		return id, errUnsafePath
	}
	const fileBasicInfo = 0
	var basic struct {
		Created, Accessed, Written, Changed int64
		Attributes, Reserved                uint32
	}
	ok, _, err := zhGetFileInfo.Call(uintptr(fd), fileBasicInfo, uintptr(unsafe.Pointer(&basic)), unsafe.Sizeof(basic))
	if ok == 0 {
		return id, err
	}
	return [7]uint64{
		uint64(info.VolumeSerialNumber), uint64(info.FileIndexHigh)<<32 | uint64(info.FileIndexLow),
		uint64(info.FileSizeHigh)<<32 | uint64(info.FileSizeLow), uint64(basic.Attributes),
		uint64(basic.Created), uint64(basic.Written), uint64(basic.Changed),
	}, nil
}

func (m *Manager) checkZH(ctx context.Context, r zhRelease, dir string, installing bool) error {
	if r.Platform != PlatformWindows {
		return m.verifyZH(ctx, r, dir)
	}
	start := time.Now()
	mode := "full"
	tree := func() (zhSnapshot, bool) {
		var snap zhSnapshot
		h := sha256.New()
		fmt.Fprintf(h, "windows-v1\x00%s\x00%s\x00", r.Signer, r.Inventory)
		count := 0
		add := func(path string, directory bool) error {
			if err := ctx.Err(); err != nil {
				return err
			}
			count++
			if count > 30000 {
				return errPublisherMismatch
			}
			id, err := zhFileIdentity(path, directory)
			if err != nil {
				return err
			}
			if id[1] == 0 || id[6] == 0 {
				snap.fullOnly = true
			}
			fmt.Fprintf(h, "%s\x00%v\n", path[len(dir):], id)
			return nil
		}
		err := add(filepath.Join(dir, "inventory.json"), false)
		if err == nil {
			err = filepath.WalkDir(filepath.Join(dir, "app"), func(path string, d os.DirEntry, err error) error {
				if err != nil {
					return err
				}
				if !d.IsDir() && !d.Type().IsRegular() {
					return errUnsafePath
				}
				return add(path, d.IsDir())
			})
		}
		snap.digest = [32]byte(h.Sum(nil))
		return snap, err == nil
	}
	err := m.checkZHCached(ctx, r, dir, installing, tree, func() error {
		mode = "quick"
		return verifyZHLauncher(ctx, dir, r)
	})
	debugLog("claude-zh check=%s install=%t ok=%t elapsed_ms=%d", mode, installing, err == nil, time.Since(start).Milliseconds())
	return err
}
