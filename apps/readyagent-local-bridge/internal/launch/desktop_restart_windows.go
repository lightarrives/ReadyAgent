//go:build windows

package launch

import (
	"context"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/appx"
)

// Match the registered MSIX entry point, never a CLI or another copy of
// the same app. Keep the PID and process creation time inside the bridge.
func runningDesktop(ctx context.Context, root string, addedAt int64) func(context.Context) error {
	exe := root
	if !strings.EqualFold(filepath.Base(root), "ClaudeZH.exe") {
		manifest, err := appx.ReadManifestDir(root)
		if err != nil || !filepath.IsLocal(manifest.Executable) || !strings.EqualFold(filepath.Ext(manifest.Executable), ".exe") {
			return nil
		}
		exe = filepath.Join(root, manifest.Executable)
	}
	run := func(ctx context.Context, instance string) (string, error) {
		const script = `$ErrorActionPreference='Stop'
    $session = (Get-Process -Id $PID).SessionId
    $apps = @(Get-Process | Where-Object { $_.SessionId -eq $session -and $_.MainWindowHandle -ne 0 -and $_.Path -eq $exe })
    if (!$apps.Count) { exit 0 }
    if ($apps.Count -ne 1) { exit 1 }
    $p=$apps[0]
    $stamp="$($p.Id)-$($p.StartTime.Ticks)"
    if (!$expected) {
      if ($addedAt -gt 0 -and ([DateTimeOffset]$p.StartTime).ToUnixTimeMilliseconds() -ge $addedAt) { exit 0 }
      Write-Output $stamp; exit 0
    }
    if ($expected -ne $stamp) { exit 1 }
    if (!$p.CloseMainWindow() -or !$p.WaitForExit(8000)) { exit 1 }
  `
		quote := func(value string) string { return "'" + strings.ReplaceAll(value, "'", "''") + "'" }
		command := exec.CommandContext(ctx, filepath.Join(systemRoot(), "System32", "WindowsPowerShell", "v1.0", "powershell.exe"), "-NoProfile", "-NonInteractive", "-Command", "$addedAt="+strconv.FormatInt(addedAt, 10)+"; $exe="+quote(exe)+"; $expected="+quote(instance)+"; "+script)
		command.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: 0x08000000}
		output, err := command.Output()
		return strings.TrimSpace(string(output)), err
	}
	probe, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	stamp, err := run(probe, "")
	if err != nil || stamp == "" {
		return nil
	}
	return func(ctx context.Context) error { _, err := run(ctx, stamp); return err }
}
