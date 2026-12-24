//go:build !darwin && !windows

package install

import "context"

func (m *Manager) checkZH(ctx context.Context, r zhRelease, dir string, installing bool) error {
	return m.verifyZH(ctx, r, dir)
}
