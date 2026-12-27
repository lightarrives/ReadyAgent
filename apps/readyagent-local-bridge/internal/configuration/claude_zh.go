package configuration

import "context"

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

// Restore the sign-in selector only for a legacy ReadyAgent gateway that
// remains active in the original app after migrating to the localized app.
// Never edit the stock library, credentials or language preferences.
func (m *Manager) legacyClaudeSignIn() (*extraFile, error) {
	if !m.isolatedClaudeDesktop() {
		return nil, nil
	}
	stock := &Manager{homeDir: m.homeDir, profiles: m.profiles}
	if !stock.claudeDesktopApplied() {
		return nil, nil
	}
	status, err := stock.globalStatusLocked(TargetClaudeDesktop)
	if err != nil {
		return nil, err
	}
	if !status.SwitchedByReadyAgent || status.Drifted || status.CurrentService != ServiceReadyAgent {
		return nil, nil
	}
	return stock.claudeModeChange("3p", "1p")
}
