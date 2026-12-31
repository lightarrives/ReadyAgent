//go:build windows

package install

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"time"
)

func TestStagedMSIXDirectoryAllowsAnotherUserToInstall(t *testing.T) {
	m := &Manager{}
	asset := Asset{TargetID: TargetCodexDesktop}
	paths := layout{baseDir: t.TempDir(), fileName: "OpenAI.Codex_26.1201.5006.0_x64__2p2nqsd0c76g0", bundle: true, locationKind: installLocationKindWindowsApps}
	if err := os.Mkdir(paths.finalPath(), 0700); err != nil {
		t.Fatal(err)
	}
	if m.hasConflict(asset, paths, ModeInstall) {
		t.Fatal("a staged MSIX directory must allow per-user registration")
	}
	paths.fileName = "unexpected-file"
	if err := os.WriteFile(filepath.Join(paths.baseDir, paths.fileName), nil, 0600); err != nil {
		t.Fatal(err)
	}
	if !m.hasConflict(asset, paths, ModeInstall) {
		t.Fatal("an unexpected file at the package path must remain a conflict")
	}
}

func TestRegistrationReportsOnlyNumericWorkerStatus(t *testing.T) {
	if registrationReply("ok") != nil {
		t.Fatal("successful registration reported an error")
	}
	var hr registrationHRESULT
	if !errors.As(registrationReply("error:0x80073D02"), &hr) || string(hr) != "0x80073D02" {
		t.Fatal("lost Windows deployment status")
	}
	err := registrationReply("error:0x80073D02 private text")
	if err == nil || errors.As(err, &hr) {
		t.Fatal("unexpected worker response must not reach the UI")
	}
}

func TestPinnedWindowsDesktopRequirements(t *testing.T) {
	m := &Manager{
		homeDir: t.TempDir(), platform: PlatformWindows, arch: ArchX64,
		writable:  func(string) bool { return true },
		freeBytes: func(string) (uint64, error) { return 16 << 30, nil },
	}
	for _, test := range []struct{ target, minimum, older string }{
		{TargetCodexDesktop, "10.0.19041", "10.0.19040"},
		{TargetClaudeDesktop, "10.0.19041", "10.0.19040"},
	} {
		found := false
		for _, asset := range DefaultAssets() {
			if asset.PlatformName() != PlatformWindows || asset.TargetID != test.target {
				continue
			}
			found = true
			for _, version := range []string{test.older, test.minimum, "10.0.22631"} {
				m.osVersion = func() (string, error) { return version, nil }
				r := m.requirements(asset)
				if r.MinOS != test.minimum || contains(r.Issues, IssueInsufficientDisk) || contains(r.Issues, IssueUnsupportedOS) != (version == test.older) {
					t.Errorf("%s on %s: minimum %s, issues %v", test.target, version, r.MinOS, r.Issues)
				}
			}
			if test.target == TargetClaudeDesktop {
				lowDisk := &Manager{
					homeDir: m.homeDir, platform: m.platform, arch: m.arch,
					writable: m.writable, osVersion: m.osVersion,
					freeBytes: func(string) (uint64, error) { return (16 << 30) - 1, nil },
				}
				if r := lowDisk.requirements(asset); !contains(r.Issues, IssueInsufficientDisk) {
					t.Errorf("offline Claude needs room for workspace expansion: %+v", r)
				}
			}
		}
		if !found {
			t.Fatalf("missing Windows asset %s", test.target)
		}
	}
}

// Opt in before updating the Windows pin. Exercise the actual downloader and
// publisher checks without registering an app in the developer's profile.
func TestPinnedCodexMSIXDownload(t *testing.T) {
	if os.Getenv("READYAGENT_RUN_INSTALL_SMOKE") != "1" {
		t.Skip("set READYAGENT_RUN_INSTALL_SMOKE=1 to verify the published Windows MSIX")
	}
	for _, asset := range DefaultAssets() {
		if asset.PlatformName() != PlatformWindows || asset.TargetID != TargetCodexDesktop {
			continue
		}
		client := newDownloadClient(&http.Transport{Proxy: nil, ForceAttemptHTTP2: true}, DefaultAllowedHosts(), "ReadyAgent-release-test")
		file, err := os.CreateTemp(t.TempDir(), "codex-*.msix")
		if err != nil {
			t.Fatal(err)
		}
		ctx := context.Background()
		err = client.fetch(ctx, asset.Primary(), file, nil)
		closeErr := file.Close()
		if err != nil {
			t.Fatal(err)
		}
		if closeErr != nil {
			t.Fatal(closeErr)
		}
		if err := authenticodeVerify(ctx, file.Name(), asset.SignerName); err != nil {
			t.Fatal(err)
		}
		id, err := readAppxIdentity(file.Name())
		if err != nil {
			t.Fatal(err)
		}
		if id.Name != asset.PackageName || id.Version != asset.Version+".0" || id.Arch != windowsPackageArch(asset.Arch) || id.RequiresElevation != asset.RequiresElevation {
			t.Fatalf("downloaded package does not match the Windows pin: %+v", id)
		}
		return
	}
	t.Fatal("no Windows Codex desktop asset")
}

func TestAppxManifestDetectsServiceElevation(t *testing.T) {
	t.Parallel()
	for _, test := range []struct {
		name, capabilities string
		want               bool
	}{
		{"old Codex", `<rescap:Capability Name="runFullTrust"/><Capability Name="internetClient"/>`, false},
		{"packaged service", `<rescap:Capability Name="packagedServices"/>`, true},
		{"local system service", `<rescap:Capability Name="localSystemServices"/>`, true},
		{"Codex sandbox service", `<rescap:Capability Name="packagedServices"/><rescap:Capability Name="localSystemServices"/>`, true},
		{"unrelated capability", `<rescap:Capability Name="unvirtualizedResources"/>`, false},
		{"similar name", `<rescap:Capability Name="packagedServicesOther"/>`, false},
	} {
		t.Run(test.name, func(t *testing.T) {
			xml := fmt.Sprintf(`<Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10" xmlns:rescap="http://schemas.microsoft.com/appx/manifest/foundation/windows10/restrictedcapabilities"><Identity Name="OpenAI.Codex" Publisher="CN=Publisher" Version="26.930.7945.0" ProcessorArchitecture="x64"/><Applications><Application Id="App"/></Applications><Capabilities>%s</Capabilities></Package>`, test.capabilities)
			identity, err := parseAppxManifest([]byte(xml))
			if err != nil {
				t.Fatal(err)
			}
			if identity.RequiresElevation != test.want {
				t.Fatalf("RequiresElevation = %v, want %v", identity.RequiresElevation, test.want)
			}
			if identity.Name != "OpenAI.Codex" || identity.Version != "26.930.7945.0" || identity.AppID != "App" {
				t.Fatalf("identity changed: %+v", identity)
			}
		})
	}
}

func TestSlowDownloadCleanupDoesNotBlockInstallResult(t *testing.T) {
	unblock, returned, finished := make(chan struct{}), make(chan struct{}), make(chan struct{})
	defer close(unblock)
	go func() {
		waitForDownloadCleanup("scratch", func(string) error {
			defer close(finished)
			<-unblock
			return nil
		}, 20*time.Millisecond)
		close(returned)
	}()
	select {
	case <-returned:
	case <-time.After(2 * time.Second):
		t.Fatal("installer would remain stuck detecting after slow cleanup")
	}
	select {
	case <-finished:
		t.Fatal("cleanup unexpectedly completed")
	default:
	}
}

func TestWindowsInstallationDenialAndSharingViolation(t *testing.T) {
	m := &Manager{platform: PlatformWindows}
	if !isCode(m.downloadLocationError(TargetCodexDesktop, syscall.ERROR_ACCESS_DENIED), "LCT-CODEX_DESKTOP-INSTALL-ACCESS_DENIED") {
		t.Fatal("directory denial reported as network failure")
	}
	for _, tc := range []struct {
		err  error
		hr   registrationHRESULT
		want string
	}{
		{syscall.ERROR_ACCESS_DENIED, "0x80070005", "ACCESS_DENIED"},
		{errSharingViolation, "0x80070020", "TARGET_IN_USE"},
		{errSharingViolation, "0x80073d02", "TARGET_IN_USE"},
	} {
		for _, target := range []string{TargetClaudeDesktop, TargetCodexDesktop, TargetCodexCLI, TargetClaudeCLI} {
			err := m.mapPlaceError(target, &os.PathError{Op: "rename", Path: "private", Err: tc.err})
			if !isCode(err, installCode(target, tc.want)) || tc.hr.reason() != tc.want {
				t.Errorf("%s %s: wanted %s, got %v / %s", target, tc.hr, tc.want, err, tc.hr.reason())
			}
		}
	}
	if registrationHRESULT("0x80073CF6").reason() != "REGISTRATION_FAILED" {
		t.Fatal("unrecognized HRESULT misclassified")
	}
}
