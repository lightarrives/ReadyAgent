package main

import (
	"context"
	"testing"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/detect"
)

type languageScan struct{ state string }

func (s *languageScan) Detect(_ context.Context, id string) (detect.State, error) {
	return detect.State{TargetID: id, UIState: s.state}, nil
}
func TestDesktopLanguageAfterDetection(t *testing.T) {
	scan := &languageScan{detect.UIStateNotInstalled}
	var applied []string
	d := desktopDefaults{scan, func(_ context.Context, s detect.State) { applied = append(applied, s.TargetID) }}
	for _, state := range []string{detect.UIStateNotInstalled, detect.UIStateUnsupported, detect.UIStateRepairable, detect.UIStateInstalledUnmanaged} {
		scan.state = state
		for _, id := range []string{"codex_cli", "claude_cli", "workbuddy_desktop", "codex_desktop", "claude_desktop"} {
			got, err := d.Detect(context.Background(), id)
			if err != nil || got.TargetID != id || got.UIState != state {
				t.Fatal(got, err)
			}
		}
	}
	if len(applied) != 2 || applied[0] != "codex_desktop" || applied[1] != "claude_desktop" {
		t.Fatal(applied)
	}
}

func TestHelperScope(t *testing.T) {
	stock := []string{"credential", "get", "--target", "claude_desktop"}
	if scoped, _, ok := claudeHelperScope(stock, true); !ok || scoped {
		t.Fatal("stock helper changed")
	}
	marked := append(stock, "--localized")
	if _, _, ok := claudeHelperScope(marked, false); ok {
		t.Fatal("stale helper used original credential")
	}
	if scoped, args, ok := claudeHelperScope(marked, true); !ok || !scoped || len(args) != 4 {
		t.Fatal("managed helper ignored")
	}
}
