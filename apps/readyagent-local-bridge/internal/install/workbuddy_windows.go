//go:build windows

package install

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/operation"
)

// The Tencent user installer is NSIS, not an MSIX deployment. Hold the
// verified file read-only without write/delete sharing until setup exits.
func (m *Manager) installWorkBuddyUser(ctx context.Context, chosen selection, mode, download string) error {
	asset := chosen.asset
	path := download + ".exe"
	if err := os.Link(download, path); err != nil {
		return m.mapPlaceError(asset.TargetID, err)
	}
	defer os.Remove(path)
	ptr, err := syscall.UTF16PtrFromString(path)
	if err != nil {
		return err
	}
	handle, err := syscall.CreateFile(ptr, syscall.GENERIC_READ, syscall.FILE_SHARE_READ, nil, syscall.OPEN_EXISTING, fileFlagOpenReparsePoint, 0)
	if err != nil {
		return m.mapPlaceError(asset.TargetID, err)
	}
	file := os.NewFile(uintptr(handle), path)
	defer file.Close()
	if err := verifyFile(ctx, file, asset.Primary()); err != nil {
		return m.mapDownloadError(ctx, asset.TargetID, err)
	}
	if err := m.bundleTools.VerifyBundle(ctx, path, asset.SignerName); err != nil {
		return m.mapPlaceError(asset.TargetID, errPublisherMismatch)
	}
	if err := m.checkInstallable(ctx, chosen, mode); err != nil {
		return err
	}
	dest := m.layoutFor(asset)
	if mode == ModeUpgrade {
		// This user installer can only update its existing per-user copy.
		if _, err := os.Lstat(filepath.Join(dest.finalPath(), "WorkBuddy.exe")); err != nil {
			return operation.Fail(installCode(asset.TargetID, "NOT_UPGRADABLE"), err)
		}
	}
	if m.hasConflict(asset, dest, mode) {
		return operation.Fail(installCode(asset.TargetID, "CONFLICT"), nil)
	}
	// NSIS requires /D to be the last argument with the absolute directory
	// unquoted, even when it contains spaces. Install into the path we probe.
	setupCtx, cancel := context.WithTimeout(ctx, packageRegisterTimeout)
	defer cancel()
	command := exec.CommandContext(setupCtx, path)
	command.SysProcAttr = &syscall.SysProcAttr{CmdLine: syscall.EscapeArg(path) + " /S /currentuser /D=" + dest.finalPath()}
	if err := command.Run(); err != nil {
		return operation.Fail(installCode(asset.TargetID, "REGISTRATION_FAILED"), err)
	}
	return nil
}
