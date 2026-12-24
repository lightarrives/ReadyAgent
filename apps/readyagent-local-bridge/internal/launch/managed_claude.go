package launch

import (
	"context"
	"os/exec"
	"path/filepath"
	"runtime"
)

// Only called for the verified component resolved inside the bridge. The
// normal Windows opener continues to accept registered MSIX packages only.
func managedClaudeOpener(normal ApplicationOpener) ApplicationOpener {
	if runtime.GOOS != "windows" {
		return normal
	}
	return func(ctx context.Context, path string) error {
		if ctx.Err() != nil || !filepath.IsAbs(path) || filepath.Base(path) != "ClaudeZH.exe" {
			return ErrProcessLaunchFailed
		}
		cmd := exec.Command(path)
		cmd.Dir = filepath.Dir(path)
		if err := cmd.Start(); err != nil {
			return err
		}
		return cmd.Process.Release()
	}
}
