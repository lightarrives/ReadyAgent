package install

import (
	"archive/zip"
	"context"
	"crypto/sha256"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/catalog"
	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/claudecode"
	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/detect"
	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/operation"
)

const ClaudeZHComponent = "claude_zh_offline"
const claudeZHMacBundle = "ReadyAgent Claude.app"

// Only release engineering may introduce a build. Neither RPC nor remote
// catalogs may substitute an executable, signer, URL or installation path.
//
//go:embed claude_zh_releases.json
var zhLock []byte

type zhRelease struct {
	Platform, Arch, Version, SHA256, Signer, Inventory string
	Size, ExpandedSize, RootFSSize                     int64
}

func (r zhRelease) source() Source {
	return Source{Kind: SourceKindReadyAgentPackage, Layout: LayoutAppBundleZip, Size: r.Size, SHA256: r.SHA256,
		URL: fmt.Sprintf("https://%s/readyagent/tools/claude_desktop/%s/%s/%s/%s/claude-zh-offline.zip", toolMirrorHost, r.Version, r.Platform, r.Arch, r.SHA256)}
}

func readZH(lock []byte, platform, arch string) (zhRelease, bool) {
	var releases []zhRelease
	var result zhRelease
	if json.Unmarshal(lock, &releases) != nil {
		return result, false
	}
	for _, r := range releases {
		if r.Platform != platform || r.Arch != arch {
			continue
		}
		mac := platform == PlatformMacOS && (arch == "arm64" || arch == "x64")
		win := platform == PlatformWindows && arch == "x64" && strings.TrimSpace(r.Signer) != "" && sha256Pattern.MatchString(r.Inventory)
		if result.Version != "" || (!mac && !win) || !versionPattern.MatchString(r.Version) || !sha256Pattern.MatchString(r.SHA256) || r.Size <= 0 || r.Size > 8<<30 || r.source().Validate() != nil {
			return zhRelease{}, false
		}
		result = r
	}
	return result, result.Version != ""
}

// A fresh Cowork VM needs space for a 10 GiB disk. Only omit that
// reservation if the user's third-party profile already has the matching
// compressed image and an expanded disk. These hints never establish trust.
func (r zhRelease) diskBudget(home string) int64 {
	conservative := max(r.Size*componentRequiredFreeFactor, 16<<30)
	if r.Platform != PlatformMacOS || r.RootFSSize <= 0 || r.ExpandedSize <= r.RootFSSize || r.ExpandedSize > 16<<30 {
		return conservative
	}
	// One scratch ZIP plus the staging tree. An existing installation stays
	// in place until the new bundle passes all checks and is renamed.
	required := r.Size + r.ExpandedSize + (2 << 30)
	vm := filepath.Join(home, "Library", "Application Support", claudecode.MacLocalizedProfile, "vm_bundles", "claudevm.bundle")
	seed, err := os.Lstat(filepath.Join(vm, "rootfs.img.zst"))
	if err != nil || !seed.Mode().IsRegular() || seed.Size() != r.RootFSSize {
		return max(conservative, required+(10<<30))
	}
	disk, err := os.Lstat(filepath.Join(vm, "rootfs.img"))
	if err != nil || !disk.Mode().IsRegular() || disk.Size() < 10<<30 {
		return max(conservative, required+(10<<30))
	}
	return required
}

func (r zhRelease) parts() []string {
	prefix := []string{"Library", "Application Support"}
	if r.Platform == PlatformWindows {
		prefix = []string{"AppData", "Local"}
	}
	return append(prefix, "com.lightarrives.readyagent", "local-coding-tools", "claude-zh")
}

func (r zhRelease) application(dir string) string {
	if r.Platform == PlatformWindows {
		return filepath.Join(dir, "app", "ClaudeZH.exe")
	}
	return filepath.Join(dir, claudeZHMacBundle)
}

func (r zhRelease) preseed(dir string) bool {
	if r.Platform == PlatformWindows {
		return claudecode.HasPreseed(dir, r.Arch)
	}
	return claudecode.HasPreseed(r.application(dir), r.Arch)
}

func (r zhRelease) state(home string) string {
	dir, err := openDirectoryChain(home, append(r.parts(), "current"), false, 0)
	if err != nil {
		return claudecode.StateMissing
	}
	defer dir.Close()
	pin, err := os.ReadFile(filepath.Join(dir.Name(), ".release"))
	info, statErr := os.Lstat(r.application(dir.Name()))
	if err != nil || string(pin) != r.SHA256 || statErr != nil || info.Mode()&os.ModeSymlink != 0 || !r.preseed(dir.Name()) {
		return claudecode.StateStale
	}
	return claudecode.StatePresent
}

// The complete localized build contains both the host and the VM. Do not
// schedule another host-only download over it.
func ClaudeZHComponents(home, platform, arch string) detect.ComponentsFunc {
	r, enabled := readZH(zhLock, platform, arch)
	if !enabled {
		return nil
	}
	return func(ctx context.Context, target string, candidate detect.Candidate) []detect.Component {
		if target != TargetClaudeDesktop {
			return nil
		}
		if catalog.CompareVersions(candidate.Version, r.Version) > 0 {
			return detect.ClaudeDesktopComponents(home, arch)(ctx, target, candidate)
		}
		state := r.state(home)
		return []detect.Component{{ID: ClaudeZHComponent, Version: r.Version, State: state, OfflineReady: state == claudecode.StatePresent}}
	}
}

func (m *Manager) prepareRequestedComponent(ctx context.Context, target, id string) (componentPlan, error) {
	if id == claudecode.ComponentID {
		return m.prepareComponent(ctx, target)
	}
	r, ok := readZH(zhLock, m.platform, m.arch)
	if !ok || id != ClaudeZHComponent || target != TargetClaudeDesktop {
		return componentPlan{}, ErrInvalidInput
	}
	state, err := m.detect(ctx, target)
	if err != nil || state.InstallationID == "" || state.UIState != detect.UIStateInstalledUnmanaged {
		return componentPlan{}, operation.Fail(installCode(target, "NOT_INSTALLED"), err)
	}
	installed, err := m.resolveInstallation(ctx, target, state.InstallationID)
	if err != nil || !filepath.IsAbs(installed.RealPath) || catalog.CompareVersions(installed.Version, r.Version) > 0 {
		return componentPlan{}, operation.Fail(installCode(target, "DETECT_MISMATCH"), err)
	}
	if r.state(m.homeDir) == claudecode.StatePresent {
		return componentPlan{}, operation.Fail(installCode(target, "ALREADY_INSTALLED"), nil)
	}
	if r.state(m.homeDir) == claudecode.StateStale {
		current := filepath.Join(append([]string{m.homeDir}, append(r.parts(), "current")...)...)
		if err := m.checkZHReplacement(r, current); err != nil {
			return componentPlan{}, m.mapPlaceError(target, err)
		}
	}
	source := r.source()
	return componentPlan{componentID: id, installationID: state.InstallationID, bundlePath: installed.RealPath,
		manifest: claudecode.Manifest{Version: r.Version}, artifact: claudecode.Artifact{Checksum: r.SHA256, Size: r.Size},
		source: source, sources: []Source{source}, catalogFirst: true, zh: r}, nil
}

func readZHInventory(dir, digest string) (map[string]string, error) {
	const limit = 16 << 20
	path := filepath.Join(dir, "inventory.json")
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() > limit {
		return nil, errPublisherMismatch
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, limit+1))
	var hashes map[string]string
	if err != nil || len(b) > limit || fmt.Sprintf("%x", sha256.Sum256(b)) != digest ||
		json.Unmarshal(b, &hashes) != nil || !sha256Pattern.MatchString(hashes["app/ClaudeZH.exe"]) {
		return nil, errPublisherMismatch
	}
	return hashes, nil
}

func verifyZHFile(ctx context.Context, path, digest string) error {
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	h := sha256.New()
	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		_, err = io.CopyN(h, f, 8<<20)
		if err == io.EOF {
			break
		}
		if err != nil {
			return err
		}
	}
	if fmt.Sprintf("%x", h.Sum(nil)) != digest {
		return errPublisherMismatch
	}
	return nil
}

// The executable digest always comes from the pinned release inventory,
// never from the local receipt.
func verifyZHLauncher(ctx context.Context, dir string, r zhRelease) error {
	hashes, err := readZHInventory(dir, r.Inventory)
	if err != nil {
		return err
	}
	return verifyZHFile(ctx, r.application(dir), hashes["app/ClaudeZH.exe"])
}

// Windows Authenticode covers the launcher, not the sibling scripts and DLLs.
// Pin the inventory independently, reject extra files and verify every digest.
func verifyZHFiles(ctx context.Context, dir, digest string) error {
	hashes, err := readZHInventory(dir, digest)
	if err != nil {
		return err
	}
	err = filepath.WalkDir(filepath.Join(dir, "app"), func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if d.IsDir() {
			return nil
		}
		name, err := filepath.Rel(dir, path)
		if err != nil || !d.Type().IsRegular() {
			return errPublisherMismatch
		}
		key := filepath.ToSlash(name)
		if digest, ok := hashes[key]; !ok || verifyZHFile(ctx, path, digest) != nil {
			return errPublisherMismatch
		}
		delete(hashes, key)
		return nil
	})
	if err != nil || len(hashes) != 0 {
		return errPublisherMismatch
	}
	return nil
}

func extractZHWindows(archive, dir string) error {
	z, err := zip.OpenReader(archive)
	if err != nil {
		return err
	}
	defer z.Close()
	root, err := os.OpenRoot(dir)
	if err != nil {
		return err
	}
	defer root.Close()
	var remaining int64 = 16 << 30
	for _, entry := range z.File {
		name, err := filepath.Localize(entry.Name)
		if err != nil || strings.ContainsAny(entry.Name, ":\\") || (!strings.HasPrefix(entry.Name, "app/") && entry.Name != "inventory.json") ||
			!entry.Mode().IsRegular() || entry.UncompressedSize64 > uint64(remaining) {
			return ErrInvalidManifest
		}
		if err = root.MkdirAll(filepath.Dir(name), 0700); err != nil {
			return err
		}
		in, err := entry.Open()
		if err != nil {
			return err
		}
		out, err := root.OpenFile(name, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
		if err != nil {
			in.Close()
			return err
		}
		n, err := io.Copy(out, io.LimitReader(in, remaining+1))
		err = errors.Join(err, in.Close(), out.Close())
		if err != nil || uint64(n) != entry.UncompressedSize64 {
			return ErrInvalidManifest
		}
		remaining -= n
	}
	return nil
}

func zhRequirement() string {
	return bundleRequirement(Asset{TeamIdentifier: "NUHSLZ4RU4", BundleIdentifier: "com.lightarrives.readyagent.claudezh"})
}

func (m *Manager) verifyZH(ctx context.Context, r zhRelease, dir string) error {
	app := r.application(dir)
	req := zhRequirement()
	if r.Platform == PlatformWindows {
		req = r.Signer
		if err := verifyZHFiles(ctx, dir, r.Inventory); err != nil {
			return err
		}
	}
	if !r.preseed(dir) {
		return newBundleFailure(errPublisherMismatch, "检查 Claude 中文离线组件", errors.New("缺少对应架构的宿主或工作区资源"))
	}
	if err := m.bundleTools.VerifyBundle(ctx, app, req); err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return newBundleFailure(errPublisherMismatch, "验证 Claude 中文组件签名", err)
	}
	if err := m.bundleTools.AssessBundle(ctx, app); err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return newBundleFailure(errPublisherMismatch, "系统安全评估 Claude 中文组件", err)
	}
	return nil
}

// Resolve only a build installed under the private component root. The launch
// manager still validates the registered original and the active profile first.
func (m *Manager) ClaudeZHApplication(ctx context.Context, version string) (string, error) {
	r, ok := readZH(zhLock, m.platform, m.arch)
	if !ok || catalog.CompareVersions(version, r.Version) > 0 {
		return "", nil
	}
	if r.state(m.homeDir) != claudecode.StatePresent {
		return "", errPublisherMismatch
	}
	dir := filepath.Join(append([]string{m.homeDir}, append(r.parts(), "current")...)...)
	if err := m.checkZH(ctx, r, dir, false); err != nil {
		return "", err
	}
	return r.application(dir), nil
}

func (m *Manager) placeZH(ctx context.Context, archive string, r zhRelease) error {
	parent, err := openDirectoryChain(m.homeDir, r.parts(), true, 0700)
	if err != nil {
		return err
	}
	defer parent.Close()
	fd := int(parent.Fd())
	name, err := randomName(componentStagingPrefix)
	if err != nil {
		return err
	}
	if err = secureMkdirAt(fd, name, 0700); err != nil {
		return err
	}
	stage := filepath.Join(parent.Name(), name)
	defer os.RemoveAll(stage)
	if m.platform == PlatformWindows {
		err = extractZHWindows(archive, stage)
	} else {
		err = m.bundleTools.ExtractZip(ctx, archive, stage)
	}
	if err != nil {
		return err
	}
	if err = m.checkZH(ctx, r, stage, true); err != nil {
		return err
	}
	if err = os.WriteFile(filepath.Join(stage, ".release"), []byte(r.SHA256), 0600); err != nil {
		return err
	}
	if err = os.WriteFile(filepath.Join(stage, ".version"), []byte(r.Version), 0600); err != nil {
		return err
	}
	current := filepath.Join(parent.Name(), "current")
	backup := ""
	if info, statErr := os.Lstat(current); statErr == nil {
		if !info.IsDir() {
			return ErrInvalidManifest
		}
		if err = m.checkZHReplacement(r, current); err != nil {
			return err
		}
		backup = name + "-previous"
		if err = secureRenameExclusiveAt(fd, "current", fd, backup); err != nil {
			return err
		}
	} else if !os.IsNotExist(statErr) {
		return statErr
	}
	if err = secureRenameExclusiveAt(fd, name, fd, "current"); err != nil {
		if backup != "" {
			err = errors.Join(err, secureRenameExclusiveAt(fd, backup, fd, "current"))
		}
		return err
	}
	if backup != "" {
		_ = os.RemoveAll(filepath.Join(parent.Name(), backup))
	}
	return nil
}

// An administrator can pre-position the exact locked ZIP for offline deployment.
// It goes through the same scratch file, size/hash and signature verification.
func (m *Manager) copyLocalZH(ctx context.Context, source Source, out *os.File) (bool, error) {
	parent, err := openDirectoryChain(m.homeDir, zhRelease{Platform: m.platform}.parts(), false, 0)
	if err != nil {
		return false, nil
	}
	defer parent.Close()
	name := source.SHA256 + ".zip"
	fd, err := secureOpenReadOnlyAt(int(parent.Fd()), name)
	if err != nil {
		return false, nil
	}
	file := os.NewFile(uintptr(fd), filepath.Join(parent.Name(), name))
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() != source.Size {
		return true, errSizeMismatch
	}
	for left := source.Size; left > 0; {
		if err := ctx.Err(); err != nil {
			return true, err
		}
		n, err := io.CopyN(out, file, min(left, 8<<20))
		if err != nil {
			return true, errDownloadFailed
		}
		left -= n
	}
	return true, nil
}

func (m *Manager) checkZHReplacement(r zhRelease, current string) error {
	pin, err := os.ReadFile(filepath.Join(current, ".release"))
	if err != nil || !sha256Pattern.Match(pin) {
		return ErrInvalidManifest
	}
	version, err := os.ReadFile(filepath.Join(current, ".version"))
	if err != nil || !versionPattern.Match(version) || catalog.CompareVersions(string(version), r.Version) > 0 {
		return ErrInvalidManifest
	}
	app := r.application(current)
	if m.platform == PlatformWindows {
		app = filepath.Dir(app)
	}
	running, err := m.bundleTools.BundleInUse(app)
	if err != nil {
		return errRunningCheckFailed
	}
	if running {
		return errTargetInUse
	}
	return nil
}
