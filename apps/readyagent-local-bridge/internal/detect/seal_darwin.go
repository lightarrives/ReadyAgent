package detect

import (
	"context"
	"crypto/sha256"
	"encoding/binary"
	"io/fs"
	"path/filepath"
	"sync"
	"syscall"
	"time"
)

// A single Bridge handles detection, planning and commit. Never persist trust
// across processes. Reuse a successful strict check only if the whole bundle
// (including nested executables and resources) has stayed unchanged.
type bundleSeal struct {
	mu     sync.Mutex
	path   string
	at     time.Time
	tree   [32]byte
	verify func(context.Context, string) error
}

func (s *bundleSeal) check(ctx context.Context, path string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	before, ok := BundleTree(ctx, path)
	if ok && path == s.path && time.Since(s.at) < 45*time.Second && before == s.tree {
		return ctx.Err()
	}
	s.path = ""
	if err := s.verify(ctx, path); err != nil {
		return err
	}
	if ok {
		after, valid := BundleTree(ctx, path)
		if valid && before == after {
			s.tree, s.at, s.path = after, time.Now(), path
		}
	}
	return ctx.Err()
}

// lstat only, never descend through symlinks. Include inode and ctime to
// invalidate even a same-sized replacement with a preserved mtime.
// BundleTree fingerprints metadata, including nested resources and symlinks.
// A staging directory may be renamed after validation. The caller must
// independently constrain the root path and verify the code identity.
func BundleTree(ctx context.Context, root string) ([32]byte, bool) {
	h := sha256.New()
	count := 0
	err := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if ctx.Err() != nil {
			return ctx.Err()
		}
		count++
		if count > 30000 {
			return fs.ErrInvalid
		}
		var st syscall.Stat_t
		if err := syscall.Lstat(path, &st); err != nil {
			return err
		}
		h.Write([]byte(path[len(root):]))
		h.Write([]byte{0})
		var buf [8]byte
		for _, v := range [...]uint64{uint64(st.Dev), st.Ino, uint64(st.Mode), uint64(st.Size), uint64(st.Ctimespec.Sec), uint64(st.Ctimespec.Nsec), uint64(st.Mtimespec.Sec), uint64(st.Mtimespec.Nsec)} {
			binary.LittleEndian.PutUint64(buf[:], v)
			h.Write(buf[:])
		}
		return nil
	})
	return [32]byte(h.Sum(nil)), err == nil
}
