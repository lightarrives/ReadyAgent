//go:build darwin || windows

package install

import (
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

const zhReceipt = ".verified-v1"

// Private cache hint, never an authorization to launch a path or a signer.
// Refuse links, shared files, unexpected modes and unbounded reads.
func matchesZHReceipt(dir *os.File, expected string) bool {
	info, err := os.Lstat(filepath.Join(dir.Name(), zhReceipt))
	if err != nil || !info.Mode().IsRegular() || info.Size() != int64(len(expected)) {
		return false
	}
	fd, err := secureOpenReadOnlyAt(int(dir.Fd()), zhReceipt)
	if err != nil {
		return false
	}
	f := os.NewFile(uintptr(fd), zhReceipt)
	defer f.Close()
	current, err := f.Stat()
	if err != nil || !os.SameFile(current, info) {
		return false
	}
	if !privateZHReceipt(f, current) {
		return false
	}
	raw, err := io.ReadAll(io.LimitReader(f, int64(len(expected)+1)))
	return err == nil && string(raw) == expected
}

type zhSnapshot struct {
	digest   [32]byte
	fullOnly bool // Filesystems without reliable change metadata cannot cache trust.
}

func (m *Manager) checkZHCached(ctx context.Context, r zhRelease, path string, installing bool,
	tree func() (zhSnapshot, bool), quick func() error) error {
	dir, err := openDirectoryChain(m.homeDir, append(r.parts(), filepath.Base(path)), false, 0)
	if err != nil {
		return err
	}
	defer dir.Close()
	if dir.Name() != path {
		return errUnsafePath
	}
	before, ok := tree()
	if !ok {
		return errPublisherMismatch
	}
	expected := fmt.Sprintf("%s %s %s %x\n", r.Arch, r.Version, r.SHA256, before.digest)
	cached := !installing && !before.fullOnly && matchesZHReceipt(dir, expected)
	if cached {
		if err := quick(); err != nil {
			return errPublisherMismatch
		}
	} else if err := m.verifyZH(ctx, r, path); err != nil {
		return err
	}
	// Never bless a tree that changed during either check.
	if after, ok := tree(); !ok || before != after {
		return errPublisherMismatch
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	if !cached && !before.fullOnly {
		// A cache write failure must not block a fully verified launch. The
		// next attempt will go through the slow path again.
		_ = replaceCacheFile(dir, zhReceipt, strings.NewReader(expected), int64(len(expected)), "")
	}
	return ctx.Err()
}
