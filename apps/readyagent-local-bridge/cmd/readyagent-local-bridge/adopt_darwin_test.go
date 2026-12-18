package main

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/detect"
)

func TestAdoptRefreshesLoginShellBeforeRedetection(t *testing.T) {
	t.Setenv("SHELL", "/bin/zsh")
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	write := func(name, text string) string {
		path := filepath.Join(home, name)
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(text), 0700); err != nil {
			t.Fatal(err)
		}
		return path
	}
	const rc = "export PATH=\"$HOME/.local/bin:$HOME/node_modules/@anthropic-ai/claude-code/bin:/usr/bin:/bin\"\n"
	script := write(".zshrc", rc)
	write("node_modules/@anthropic-ai/claude-code/bin/claude", "#!/bin/sh\necho '2.1.333 (Claude Code)'\n")
	detector, err := detect.NewSystemDetector(home)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	before, err := detector.Detect(ctx, detect.TargetClaudeCLI)
	if err != nil || before.InstallSource != detect.SourceNPM || before.InstalledVersion != "2.1.333" {
		t.Fatalf("before: %+v %v", before, err)
	}

	// A new launcher in an existing PATH directory shadows the npm copy
	// immediately. No startup file edits or waiting for the cache TTL needed.
	binary := write(".local/share/claude/versions/2.1.346", "#!/bin/sh\necho '2.1.346 (Claude Code)'\n")
	launcher := filepath.Join(home, ".local/bin/claude")
	if err := os.MkdirAll(filepath.Dir(launcher), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(binary, launcher); err != nil {
		t.Fatal(err)
	}
	lookup := detector.LoginShellLookup()
	if err := shellPathEnsurer(home, lookup).Ensure(ctx, "claude", launcher); err != nil {
		t.Fatal(err)
	}
	after, err := detector.Detect(ctx, detect.TargetClaudeCLI)
	if err != nil || after.InstallSource != detect.SourceOfficial || after.InstalledVersion != "2.1.346" {
		t.Fatalf("after: %+v %v", after, err)
	}
	if data, err := os.ReadFile(script); err != nil || string(data) != rc {
		t.Fatal("unnecessary .zshrc edit")
	}
}
