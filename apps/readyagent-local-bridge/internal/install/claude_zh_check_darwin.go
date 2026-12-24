package install

import (
	"context"
	"os"
	"syscall"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/detect"
)

func privateZHReceipt(_ *os.File, info os.FileInfo) bool {
	st := info.Sys().(*syscall.Stat_t)
	return info.Mode().Perm() == 0600 && st.Nlink == 1 && st.Uid == uint32(os.Geteuid())
}

func (m *Manager) checkZH(ctx context.Context, r zhRelease, path string, installing bool) error {
	if r.Platform != PlatformMacOS || m.bundleTools.VerifyIdentity == nil {
		return m.verifyZH(ctx, r, path)
	}
	app := r.application(path)
	return m.checkZHCached(ctx, r, path, installing,
		func() (zhSnapshot, bool) {
			digest, ok := detect.BundleTree(ctx, app)
			return zhSnapshot{digest: digest}, ok
		},
		func() error { return m.bundleTools.VerifyIdentity(ctx, app, zhRequirement()) })
}
