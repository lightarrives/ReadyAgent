package install

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"testing"
	"time"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/claudecode"
	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/detect"
)

func TestOfflineClaudeSelection(t *testing.T) {
	for _, a := range DefaultAssets() {
		if a.TargetID != TargetClaudeDesktop {
			continue
		}
		t.Run(a.PlatformName()+"/"+a.Arch, func(t *testing.T) {
			installed := detect.State{UIState: detect.UIStateInstalledUnmanaged, InstallSource: detect.SourceOfficial, InstalledVersion: a.Version}
			// An older channel may still advertise the online package, even for the same version.
			online := a
			online.Sources = []Source{{URL: "https://downloads.claude.ai/standard.msix"}}
			m := &Manager{assets: map[string]Asset{a.TargetID: a}, now: time.Now}
			m.catalog = &catalogState{expires: time.Now().Add(time.Hour), entries: map[string]catalogEntry{a.TargetID: {current: online}}}
			chosen, ok := m.assetFor(a.TargetID)
			if !ok || !chosen.claudeOffline() || needsUpgrade(online, installed) {
				t.Fatal("standard package selected")
			}
			result := m.Availability(context.Background(), a.TargetID, installed)
			if !result.UpdateAvailable || result.AvailableVersion != installed.InstalledVersion {
				t.Fatal("same-version repair skipped")
			}
			if a.seedWindowsClaude(ModeUpgrade, installed.InstalledVersion) != (a.PlatformName() == PlatformWindows) || a.seedWindowsClaude(ModeInstall, "") || a.seedWindowsClaude(ModeUpgrade, "1.0.0") {
				t.Fatal("incorrect MSIX repair mode")
			}
			installed.Components = []detect.Component{{ID: claudecode.ComponentID, State: claudecode.StatePresent, OfflineReady: true}}
			if m.Availability(context.Background(), a.TargetID, installed).UpdateAvailable {
				t.Fatal("repeated repair")
			}
			installed.InstalledVersion = "1.0.0"
			if !needsUpgrade(a, installed) {
				t.Fatal("old version skipped")
			}
			installed.InstalledVersion = "99.0.0"
			installed.Components = nil
			if needsUpgrade(a, installed) {
				t.Fatal("downgrade offered")
			}
		})
	}
}

func TestSeedOnlyVerifiedCompressedCache(t *testing.T) {
	if runtime.GOOS != "darwin" && runtime.GOOS != "windows" {
		t.Skip("requires secure filesystem primitives")
	}
	dir, err := os.Open(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer dir.Close()
	const name = "rootfs.vhdx.zst"
	read := func(n string) string {
		data, err := os.ReadFile(filepath.Join(dir.Name(), n))
		if err != nil {
			t.Fatal(err)
		}
		return string(data)
	}
	for _, n := range []string{name, "sessiondata.vhdx", "." + name + ".origin"} {
		if err := os.WriteFile(filepath.Join(dir.Name(), n), []byte("existing"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	var buf bytes.Buffer
	w := zip.NewWriter(&buf)
	dst, err := w.Create("app/resources/preseed/vm_bundle/" + name)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = dst.Write([]byte("payload")); err != nil {
		t.Fatal(err)
	}
	if err = w.Close(); err != nil {
		t.Fatal(err)
	}
	archive, err := zip.NewReader(bytes.NewReader(buf.Bytes()), int64(buf.Len()))
	if err != nil {
		t.Fatal(err)
	}
	a := claudecode.Artifact{Size: 7, Checksum: "invalid"}
	if err = seedVMFile(dir, archive, name, a, "new"); err == nil || read(name) != "existing" || read("."+name+".origin") != "existing" {
		t.Fatal("unverified file committed")
	}
	a.Checksum = fmt.Sprintf("%x", sha256.Sum256([]byte("payload")))
	if err = seedVMFile(dir, archive, name, a, "new"); err != nil {
		t.Fatal(err)
	}
	if read(name) != "payload" || read("."+name+".origin") != "new" || read("sessiondata.vhdx") != "existing" {
		t.Fatal("wrong files replaced")
	}
}
