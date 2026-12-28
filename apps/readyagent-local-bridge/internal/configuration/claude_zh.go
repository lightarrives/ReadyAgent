package configuration

import (
	"context"
	"errors"
)

// InitializeLocalizedClaude carries over the service selection once. Rebuild the
// entry with our own helper and the current credential profile, never copy cookies,
// encrypted history, third-party configuration or a previous verification result.
func (m *Manager) InitializeLocalizedClaude(ctx context.Context, installationID string) {
	if !m.isolatedClaudeDesktop() || installationID == "" {
		return
	}
	if err := m.initializeLocalizedClaude(ctx, installationID); err != nil && m.traceProbe != nil {
		m.traceProbe("desktop.localized", m.claudeDesktopConfigPath(), err)
	}
}

func (m *Manager) initializeLocalizedClaude(ctx context.Context, installationID string) error {
	const target = TargetClaudeDesktop
	m.mu.Lock()
	defer m.mu.Unlock()
	marker := m.manifestPath(target + ".zh.initialized")
	before, err := m.snapshot(marker, false)
	if err != nil || before.Exists {
		return err
	}
	finish := func() error { return m.atomicWriteCAS(marker, []byte("{}\n"), 0600, before) }
	for _, path := range []string{m.globalManifestPath(target), m.claudeDesktopMetaPath(), m.claudeDesktopConfigPath()} {
		state, err := m.snapshot(path, false)
		if err != nil {
			return err
		}
		if state.Exists {
			return finish()
		}
	}
	stock := &Manager{homeDir: m.homeDir, profiles: m.profiles}
	status, err := stock.globalStatusLocked(target)
	if err != nil {
		return err
	}
	if !status.SwitchedByReadyAgent || status.Drifted || status.CurrentService != ServiceReadyAgent {
		return finish()
	}
	if m.policyConflict(target) {
		return ErrPolicyConflict
	}
	plan, err := m.planGlobalLocked(ctx, target, installationID, PlanTypeSwitchGlobal, nil, nil)
	if err != nil {
		return err
	}
	pending := m.plans[plan.PlanID]
	delete(m.plans, plan.PlanID)
	if plan.ProfileVersion != status.ProfileVersion || pending.ConfigBefore.Exists || pending.ManifestBefore.Exists {
		return ErrPreconditionChanged
	}
	if _, err = m.executeGlobalLocked(ctx, pending); err != nil {
		return err
	}
	return finish()
}

// UseLocalizedClaude resolves the application from the same profile used by
// preflight. An inconsistent switch must never launch a different gateway.
func (m *Manager) UseLocalizedClaude() (bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	status, err := m.globalStatusLocked(TargetClaudeDesktop)
	if err != nil {
		return false, err
	}
	if status.SwitchedByReadyAgent {
		if status.Drifted || status.CurrentService != ServiceReadyAgent {
			return false, ErrClaudeModelSetup
		}
		return true, nil
	}
	// Older builds sometimes restored only the isolated profile. Repair a
	// leftover stock selector on open even if there is no new restore plan.
	changes, err := m.legacyClaudeSignIn()
	if err != nil || len(changes) == 0 {
		return false, err
	}
	_, err = m.applyClaudeSelectors(changes)
	return false, err
}

// Restore the sign-in selector only for a legacy ReadyAgent gateway that
// remains active in the original app after migrating to the localized app.
// Keep all entries, credentials and language preferences.
func (m *Manager) legacyClaudeSignIn() ([]*extraFile, error) {
	if !m.isolatedClaudeDesktop() {
		return nil, nil
	}
	stock := &Manager{homeDir: m.homeDir, profiles: m.profiles}
	meta, err := stock.snapshot(stock.claudeDesktopMetaPath(), false)
	if err != nil || !claudeDesktopEntrySelected(meta) {
		return nil, err
	}
	// The old gateway may no longer be in the active provider set. Establish
	// ownership from the stock manifest, managed fingerprint and exact helper,
	// independently of the newly selected provider or saved credentials.
	const target = TargetClaudeDesktop
	state, err := stock.snapshot(stock.globalManifestPath(target), false)
	if err != nil {
		return nil, err
	}
	item, ok := decodeGlobalManifest(target, state.Bytes)
	if !ok {
		return nil, nil
	}
	config, err := stock.snapshot(stock.globalConfigPath(target), false)
	if err != nil || stock.globalDrifted(target, item, config) {
		return nil, err
	}
	root, err := decodeJSONObject(config.Bytes)
	if err != nil || root["inferenceProvider"] != "gateway" || root["inferenceCredentialHelper"] != stock.claudeDesktopHelperPath() {
		return nil, nil
	}
	// Claude 20 can clear deploymentMode on logout and offer the applied
	// gateway on the next sign-in screen. Deselect it without deleting it
	// or activating the first remaining third-party account.
	index, err := decodeJSONObject(meta.Bytes)
	if err != nil {
		return nil, err
	}
	index["appliedId"] = ""
	desired, err := encodeJSONObject(index)
	if err != nil {
		return nil, err
	}
	changes := []*extraFile{{Path: stock.claudeDesktopMetaPath(), Before: meta, Desired: desired}}
	mode, err := stock.claudeModeChange("3p", "1p")
	if err != nil {
		return nil, err
	}
	if mode != nil {
		changes = append(changes, mode)
	}
	return changes, nil
}

// Selector changes share the enclosing switch's rollback, including when
// Claude writes its preferences between our snapshot and the second write.
func (m *Manager) applyClaudeSelectors(changes []*extraFile) (func() error, error) {
	written := 0
	undo := func() error {
		var result error
		for i := written - 1; i >= 0; i-- {
			c := changes[i]
			applied := snapshotForContent(c.Desired, fileModeOr(c.Before, 0600))
			if err := m.restoreSnapshotCAS(c.Path, applied, c.Before); err != nil {
				result = ErrRollbackFailed
			}
		}
		return result
	}
	for _, c := range changes {
		if err := m.atomicWriteCAS(c.Path, c.Desired, fileModeOr(c.Before, 0600), c.Before); err != nil {
			return nil, errors.Join(err, undo())
		}
		written++
	}
	return undo, nil
}
