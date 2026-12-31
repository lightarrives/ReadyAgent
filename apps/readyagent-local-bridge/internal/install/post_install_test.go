package install

import (
	"context"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/claudecode"
	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/detect"
	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/operation"
)

func TestOfflineUpgradeBeforeLocalizedProvision(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("macOS bundle fixture")
	}
	for _, arch := range []string{ArchARM64, ArchX64} {
		t.Run(arch, func(t *testing.T) {
			var seeds []string
			for _, file := range []string{"claude-code/darwin-" + arch + ".tar.zst", "claude-code/linux-" + arch + ".zst", "vm_bundle/rootfs.img.zst", "vm_bundle/initrd.zst", "vm_bundle/initrd-micro.zst", "vm_bundle/vmlinuz.zst"} {
				seeds = append(seeds, "Contents/Resources/preseed/"+file)
			}
			data := fakeBundleZip(t, seeds...)
			f := newFixture(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.Header().Set("Content-Length", itoa(len(data)))
				_, _ = w.Write(data)
			}), func(assets map[string]Asset) {
				base := strings.TrimSuffix(assets[TargetCodexCLI].Primary().URL, "/codex.tar.gz")
				assets[TargetClaudeDesktop] = Asset{TargetID: TargetClaudeDesktop, Arch: ArchARM64, Version: testDesktopVersion, Source: SourceOfficialAnthropic,
					BundleName: testDesktopBundle, BundleIdentifier: testDesktopID, TeamIdentifier: testDesktopTeam,
					Sources: []Source{{Kind: SourceKindOfficial, URL: base + "/Claude-offline.dmg", Size: int64(len(data)), SHA256: digestOf(data), Layout: LayoutAppBundleDMG}}}
			})
			m := f.manager
			asset := m.assets[TargetClaudeDesktop]
			asset.Arch = arch
			m.arch = arch
			m.assets[TargetClaudeDesktop] = asset
			m.bundleTools.ExtractDMG = func(_ context.Context, _ string, dir string, _ []string) error { return unzipBytesInto(data, dir) }
			f.detector.SetComponents(ClaudeZHComponents(f.home, PlatformMacOS, arch))
			old := writeDamagedDesktopBundle(t, f.systemApplications, testDesktopBundle)
			if err := os.Remove(filepath.Join(old, badSealMarker)); err != nil {
				t.Fatal(err)
			}
			final := f.runInstall(t, TargetClaudeDesktop, ModeUpgrade)
			if final.State != operation.StateSucceeded {
				t.Fatalf("stage=%s code=%s detail=%s", final.Stage, describeCode(final.ErrorCode), describeCode(final.ErrorDetail))
			}
			state := final.Result.(Result).ToolState
			if len(state.Components) != 1 || state.Components[0].ID != ClaudeZHComponent || state.Components[0].State != claudecode.StateMissing || needsUpgrade(asset, state) {
				t.Fatal("must leave localized runtime pending without re-offering the official upgrade", state)
			}
			// The opposite mix-up must not mask missing vendor resources.
			state.Components[0].State = claudecode.StatePresent
			state.Components[0].OfflineReady = true
			if err := os.Remove(filepath.Join(old, seeds[0])); err != nil {
				t.Fatal(err)
			}
			if detail := m.postInstallIssue(context.Background(), asset, state, nil); !strings.Contains(detail, "官方离线") {
				t.Fatalf("missing preseed accepted: %s", detail)
			}
		})
	}
}

func TestPostInstallVerificationReasons(t *testing.T) {
	m := &Manager{}
	for _, asset := range DefaultAssets() {
		if asset.TargetID != TargetClaudeDesktop && asset.TargetID != TargetCodexDesktop {
			continue
		}
		state := detect.State{InstalledVersion: asset.Version, InstallSource: detect.SourceOfficial, UIState: detect.UIStateInstalledUnmanaged}
		if asset.TargetID == TargetClaudeDesktop {
			state.Components = []detect.Component{{ID: claudecode.ComponentID, State: claudecode.StatePresent, OfflineReady: true}, {ID: ClaudeZHComponent, State: claudecode.StateMissing}}
			if componentPresent(state, ClaudeZHComponent) {
				t.Fatal("host satisfied the wrong component")
			}
		}
		check := func(err error) string { return m.postInstallIssue(context.Background(), asset, state, err) }
		if issue := check(nil); issue != "" {
			t.Fatal(asset.TargetID, asset.PlatformName(), issue)
		}
		if issue := check(errors.New("private-path")); strings.Contains(issue, "private-path") || issue == "" {
			t.Fatal(issue)
		}
		if !strings.Contains(check(detect.ErrProbeTimeout), "超时") {
			t.Fatal("timeout lost")
		}
		for reason, hint := range map[string]string{
			"UNTRUSTED_PATH": "路径", "VERSION_UNKNOWN": "识别",
			"PLATFORM_UNSUPPORTED": "系统", "DAMAGED": "签名", "LAYOUT_INCOMPLETE": "运行文件",
		} {
			state.UIState = detect.UIStateUnsupported
			state.ErrorCode = "LCT-" + strings.ToUpper(asset.TargetID) + "-DETECT-" + reason
			if !strings.Contains(check(nil), hint) {
				t.Fatal(reason, check(nil))
			}
		}
		state.UIState = detect.UIStateInstalledUnmanaged
		state.ErrorCode = ""
		state.InstallSource = detect.SourceUnknown
		if check(nil) == "" {
			t.Fatal("unknown source accepted")
		}
		state.InstallSource = detect.SourceOfficial
		state.InstalledVersion = "1.0.0"
		detail := check(nil)
		if !strings.Contains(detail, asset.Version) || !strings.Contains(detail, state.InstalledVersion) {
			t.Fatal(detail)
		}
		var failure *operation.Failure
		wrapped := switchDetectionFailure(asset.TargetID, ModeUpgrade, operation.FailDetail(installCode(asset.TargetID, "DETECT_MISMATCH"), detail, nil))
		if !errors.As(wrapped, &failure) || failure.Detail != detail || failure.Code != installCode(asset.TargetID, "UPGRADE_FAILED") {
			t.Fatal(wrapped)
		}
	}
}

func TestWindowsOfflineClaudeChecksStockRuntimeWithoutLocalization(t *testing.T) {
	m := &Manager{platform: PlatformWindows}
	for _, a := range DefaultAssets() {
		if a.TargetID != TargetClaudeDesktop || a.PlatformName() != PlatformWindows || !a.claudeOffline() {
			continue
		}
		s := detect.State{UIState: detect.UIStateInstalledUnmanaged, InstallSource: detect.SourceOfficial, InstalledVersion: a.Version,
			Components: []detect.Component{{ID: claudecode.ComponentID, State: claudecode.StatePresent, OfflineReady: true}}}
		if issue := m.postInstallIssue(context.Background(), a, s, nil); issue != "" || needsUpgrade(a, s) {
			t.Fatalf("stock runtime should be sufficient: %s", issue)
		}
		s.Components = nil
		if issue := m.postInstallIssue(context.Background(), a, s, nil); issue == "" || !needsUpgrade(a, s) {
			t.Fatal("missing runtime ignored")
		}
		s.InstalledVersion = "99.0.0"
		if needsUpgrade(a, s) {
			t.Fatal("would downgrade newer Claude")
		}
		return
	}
	t.Fatal("no official offline Windows asset")
}
