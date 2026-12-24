//go:build !windows

package configuration

import (
	"path/filepath"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/claudecode"
)

// claudeDesktopSupportRoot is where Claude Desktop keeps its third-party
// configuration on macOS: ~/Library/Application Support/Claude-3p.
func (m *Manager) claudeDesktopSupportRoot() string {
	name := claudeDesktopSupportDir
	if m.isolatedClaudeDesktop() {
		name = claudecode.MacLocalizedProfile
	}
	return filepath.Join(m.homeDir, "Library", "Application Support", name)
}

// claudeDesktopHelperPath is the no-argument credential helper the app runs.
func (m *Manager) claudeDesktopHelperPath() string {
	name := claudeDesktopHelperName
	if m.isolatedClaudeDesktop() {
		name += "-zh"
	}
	return filepath.Join(m.homeDir, "Library", "Application Support", applicationSupportID, "local-coding-tools", name)
}

// ensureClaudeDesktopHelper writes (or refreshes) the one-line shell wrapper
// that execs the Bridge with the fixed credential arguments.
func (m *Manager) ensureClaudeDesktopHelper() error {
	quoted, err := shellQuote(m.helperExecutable)
	if err != nil {
		return err
	}
	suffix := ""
	if m.isolatedClaudeDesktop() {
		suffix = " --localized"
	}
	content := []byte("#!/bin/sh\n# Written by ReadyAgent AI for Claude Desktop (inferenceCredentialHelper).\nexec " + quoted + " credential get --target " + TargetClaudeDesktop + suffix + "\n")
	path := m.claudeDesktopHelperPath()
	current, err := m.snapshot(path, true)
	if err != nil {
		return err
	}
	if current.Exists && string(current.Bytes) == string(content) && current.Mode.Perm() == 0o700 {
		return nil
	}
	return m.atomicWriteCAS(path, content, 0o700, current)
}

func (m *Manager) claudeLanguageRoots() map[string]string {
	if m.isolatedClaudeDesktop() {
		return map[string]string{"localized": m.claudeDesktopSupportRoot()}
	}
	return map[string]string{
		"official": filepath.Join(m.homeDir, "Library", "Application Support", "Claude"),
		"gateway":  m.claudeDesktopSupportRoot(),
	}
}
