package install

import (
	"archive/zip"
	"context"
	"io"
	"os"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/claudecode"
)

// The offline and standard MSIX have the same package full name. Reuse the
// verified per-user host installer and Claude's compressed VM cache format.
func (m *Manager) seedInstalledClaude(ctx context.Context, plan pendingPlan, path string) error {
	if !plan.asset.seedWindowsClaude(plan.public.Mode, plan.fromVersion) || m.resolveInstallation == nil {
		return ErrInvalidManifest
	}
	if err := m.bundleTools.VerifyBundle(ctx, path, plan.asset.SignerName); err != nil {
		return errPublisherMismatch
	}
	file, err := os.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	source := plan.asset.Primary()
	if err := verifyFile(ctx, file, source); err != nil {
		return err
	}
	archive, err := zip.NewReader(file, source.Size)
	if err != nil {
		return errArchiveInvalid
	}
	state, err := m.detect(ctx, TargetClaudeDesktop)
	if err != nil || !installedOfficial(state) || state.InstalledVersion != plan.fromVersion {
		return errConflict
	}
	resolved, err := m.resolveInstallation(ctx, TargetClaudeDesktop, state.InstallationID)
	if err != nil || resolved.Version != plan.fromVersion {
		return errConflict
	}
	manifest, err := m.readHostManifest(resolved.RealPath)
	if err != nil || manifest.Version != claudecode.OfflineHostVersion {
		return errArchiveInvalid
	}
	artifact, ok := claudecode.HostArtifact(manifest, m.arch)
	if !ok {
		return errArchiveInvalid
	}
	status := claudecode.Status(m.homeDir, manifest, m.arch)
	if status.State != claudecode.StatePresent {
		host, err := archive.Open("app/resources/preseed/claude-code/win32-x64.zst")
		if err != nil {
			return errArchiveInvalid
		}
		defer host.Close()
		storage, err := openDirectoryChain(m.homeDir, claudecode.StorageDirParts(), true, 0700)
		if err != nil {
			return err
		}
		defer storage.Close()
		tmp, name, err := createTemporaryAt(storage, ".readyagent-seed-")
		if err != nil {
			return err
		}
		defer secureUnlinkAt(int(storage.Fd()), name)
		defer tmp.Close()
		src := Source{Layout: LayoutHostBinaryZst, Size: artifact.Size, SHA256: artifact.Checksum}
		if _, err := io.Copy(tmp, io.LimitReader(host, artifact.Size+1)); err != nil {
			return err
		}
		if err := verifyFile(ctx, tmp, src); err != nil {
			return err
		}
		component := componentPlan{manifest: manifest, artifact: artifact, stale: status.State == claudecode.StateStale}
		if err := m.placeHostBundle(ctx, storage, component, tmp, src); err != nil {
			return err
		}
	}
	if !claudecode.VMCLIReady(m.homeDir, m.arch) {
		vmDir, err := openDirectoryChain(m.homeDir, claudecode.VMCLIDirParts(), true, 0700)
		if err != nil {
			return err
		}
		defer vmDir.Close()
		if err := seedVMCLI(vmDir, archive); err != nil {
			return err
		}
	}
	if claudecode.CachedWorkspace(m.homeDir, m.arch, manifest.Version) {
		return nil
	}
	dir, err := openDirectoryChain(m.homeDir, claudecode.WindowsVMDirParts(), true, 0700)
	if err != nil {
		return err
	}
	defer dir.Close()
	for name, artifact := range claudecode.WindowsVMFiles {
		if err := ctx.Err(); err != nil {
			return err
		}
		if err := seedVMFile(dir, archive, name, artifact, claudecode.WorkspaceOrigin); err != nil {
			return err
		}
	}
	return nil
}
