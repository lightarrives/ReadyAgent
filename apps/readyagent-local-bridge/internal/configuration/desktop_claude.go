package configuration

// Claude Desktop (M3, target claude_desktop). Claude Desktop reads its
// single-machine third-party inference configuration from the "config
// library": ~/Library/Application Support/Claude-3p/configLibrary/_meta.json
// names the applied entry and <id>.json holds that entry's keys (spike S2,
// 2026-09-09). ReadyAgent owns exactly one entry with a fixed id: switching writes
// that file and points appliedId at it; the user's own entries are never
// edited. Restoring removes ReadyAgent's entry and points appliedId back.
//
// The credential helper must be an executable that runs with no arguments and
// prints the token, and it must not live under Desktop/Documents/Downloads
// (macOS TCC blocks the app there), so the Bridge writes a one-line wrapper in
// its own Application Support directory that execs itself with the fixed
// `credential get --target claude_desktop` arguments.

import (
	"context"
	"encoding/json"
	"errors"
	"path/filepath"
	"slices"
	"strings"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/gatewaymodels"
)

const (
	// ReadyAgentClaudeDesktopConfigID is the configLibrary entry ReadyAgent owns.
	ReadyAgentClaudeDesktopConfigID   = "5a7d0b3c-2e41-4c8f-9b16-3f0e8d6a2c19"
	readyagentClaudeDesktopConfigName = "ReadyAgent"
	// The account area at the bottom-left of Claude.app shows
	// deploymentDisplayName / deploymentDisplaySubtitle in third-party mode
	// (schema keys since 1.24012.0; older builds drop unknown keys with a
	// notice). Without them the app falls back to the machine name (test Mac,
	// 2026-09-17) while Codex shows "ReadyAgent AI" from its provider name.
	readyagentClaudeDesktopDeploymentName     = "ReadyAgent"
	readyagentClaudeDesktopDeploymentSubtitle = "ReadyAgent 模型 API"
	claudeDesktopSupportDir                   = "Claude-3p"
	claudeDesktopLibraryDir                   = "configLibrary"
	claudeDesktopMetaFile                     = "_meta.json"
	claudeDesktopHelperName                   = "claude-desktop-credential"
	// ClaudeDesktopHelperExecutable is the file name the Bridge copies itself
	// to for Claude Desktop on Windows. The app executes
	// inferenceCredentialHelper with execFile and no arguments, so a shell
	// wrapper is not an option there; a second copy of the Bridge under this
	// name recognises itself by its file name at startup and behaves as
	// `credential get --target claude_desktop` (cmd/readyagent-local-bridge).
	ClaudeDesktopHelperExecutable = "readyagent-claude-desktop-helper.exe"
	claudeDesktopHelperTTLSeconds = 600
	fileKindClaudeDesktopLibrary  = "claude_desktop_config_library"
)

// claudeDesktopManagedKeys is the managed region of ReadyAgent's library entry.
var claudeDesktopManagedKeys = []string{
	"inferenceProvider", "inferenceGatewayBaseUrl", "inferenceCredentialKind", "inferenceCredentialHelper",
	"inferenceCredentialHelperTtlSec", "inferenceModels", "chatTabEnabled", "modelDiscoveryEnabled",
}

// claudeDesktopManagedKeysV2 is the schema 2 region, before model discovery.
var claudeDesktopManagedKeysV2 = []string{
	"inferenceProvider", "inferenceGatewayBaseUrl", "inferenceCredentialKind", "inferenceCredentialHelper",
	"inferenceCredentialHelperTtlSec", "inferenceModels", "chatTabEnabled",
}

// claudeDesktopOriginal records what the switch changed in _meta.json.
type claudeDesktopOriginal struct {
	MetaExisted       bool   `json:"meta_existed"`
	PreviousAppliedID string `json:"previous_applied_id"`
}

type claudeDesktopCatalog struct {
	ProfileVersion string   `json:"profile_version"`
	Models         []string `json:"models"`
	ConfiguredOnly bool     `json:"configured_only,omitempty"`
}

var (
	ErrClaudeModelsUnconfigured = errors.New("configuration: configure a Claude model for this endpoint")
	ErrClaudeModelsEmpty        = errors.New("configuration: no compatible Claude model")
	ErrClaudeModelsUnavailable  = errors.New("configuration: Claude catalog unavailable")
	ErrClaudeModelSetup         = errors.New("configuration: Claude desktop setup changed")
)

// PrepareManagedDesktop uses the switch record as the user's intent. A saved
// API key alone also exists after an explicit restore and cannot imply intent.
func (m *Manager) PrepareManagedDesktop(ctx context.Context, target, installationID string) (bool, error) {
	managed, _, err := m.prepareManagedDesktop(ctx, target, installationID)
	return managed, err
}

// Reconciliation already builds a fresh catalog, so only intact configurations
// need a separate refresh. Official launches skip both paths.
func (m *Manager) prepareManagedDesktop(ctx context.Context, target, installationID string) (bool, catalogChange, error) {
	m.EnsureDesktopLanguage(target)
	record, err := m.snapshot(m.globalManifestPath(target), false)
	if err != nil {
		return false, catalogChange{}, err
	}
	if _, ok := decodeGlobalManifest(target, record.Bytes); record.Exists && !ok {
		return false, catalogChange{}, ErrGlobalParseFailed
	}
	status, err := m.GlobalStatus(ctx, target)
	if err != nil || (!status.SwitchedByReadyAgent && !(status.CurrentService == ServiceReadyAgent && status.Drifted)) {
		return false, catalogChange{}, err
	}
	if status.CurrentService == ServiceReadyAgent && !status.Drifted && !status.UpgradeAvailable {
		if target == TargetCodexDesktop && m.codexCatalogEnabledFeature() {
			status, err := m.refreshGlobalModelCatalog(ctx, target, true)
			return true, status, err
		}
		return true, catalogChange{}, nil
	}
	plan, err := m.PlanWithType(ctx, target, installationID, PlanTypeReconcileGlobal)
	if err != nil {
		if target == TargetCodexDesktop && errors.Is(err, ErrValidationFailed) {
			return true, catalogChange{}, codexLaunchFailure(ValidationReason(err))
		}
		return true, catalogChange{}, err
	}
	_, err = m.Execute(ctx, plan.PlanID)
	return true, catalogChange{status: plan.catalogStatus}, err
}

// PrepareClaudeDesktop checks the active configuration before the launcher opens
// Claude. An official launch never contacts a third-party gateway.
func (m *Manager) PrepareClaudeDesktop(ctx context.Context, installationID string, fetch func(context.Context, GatewayProfile) ([]string, error)) (string, int64, error) {
	const target = TargetClaudeDesktop
	managed, err := m.PrepareManagedDesktop(ctx, target, installationID)
	if err != nil {
		return "", 0, ErrClaudeModelSetup
	}
	if !managed {
		return "", 0, nil
	}
	if err := m.ensureClaudeDesktopHelper(); err != nil {
		return "", 0, ErrClaudeModelSetup
	}
	status, err := m.GlobalStatus(ctx, target)
	if err != nil || !status.SwitchedByReadyAgent || status.Drifted {
		return "", 0, ErrClaudeModelSetup
	}
	auth, err := m.resolveAuthorization(ctx, target)
	if err != nil {
		return "", 0, gatewaymodels.ErrAccessDenied
	}
	profile, ok := m.profiles[auth.Environment][target]
	if !ok || profile.Version != status.ProfileVersion || profile.Version != auth.ProfileVersion || status.CurrentService != ServiceReadyAgent {
		return "", 0, ErrClaudeModelSetup
	}
	before, err := m.snapshot(m.globalManifestPath(target), false)
	if err != nil {
		return "", 0, ErrClaudeModelSetup
	}
	models, fetchErr := fetch(ctx, profile)
	m.mu.Lock()
	defer m.mu.Unlock()
	state, err := m.snapshot(m.globalManifestPath(target), false)
	if err != nil {
		return "", 0, ErrClaudeModelSetup
	}
	current, authErr := m.resolveAuthorization(ctx, target)
	if authErr != nil || current != auth || !sameSnapshot(before, state) {
		return "", 0, ErrPreconditionChanged
	}
	recorded, ok := decodeGlobalManifest(target, state.Bytes)
	if !ok || recorded.ProfileVersion != profile.Version {
		return "", 0, ErrClaudeModelSetup
	}
	// Switching writes the configured models before the first successful
	// discovery. Later launches compare with the last list actually applied.
	previous := profile.DesktopModels
	if recorded.DesktopCatalog != nil {
		previous = recorded.DesktopCatalog.Models
	}
	var change catalogChange
	configuredOnly := false
	switch {
	case errors.Is(fetchErr, gatewaymodels.ErrInsufficientBalance):
		// The existing configuration has already passed local validation. Keep
		// the picker and the last good catalog untouched until the next refresh.
		return "insufficient_balance", 0, nil
	case fetchErr == nil && len(models) == 0:
		// Neither a manually configured list nor a failed access check is
		// evidence of a working picker. Never replace a good list with [].
		cache := recorded.DesktopCatalog
		if cache != nil && cache.ProfileVersion == profile.Version && !cache.ConfiguredOnly && len(cache.Models) > 0 {
			return "cached_empty", 0, nil
		}
		if cache == nil || cache.ConfiguredOnly {
			models = m.readPicker(target, profile).Models
		}
		if len(models) == 0 {
			return "", 0, ErrClaudeModelsEmpty
		}
		change.status = "cached_empty"
	case fetchErr == nil:
		if len(previous) > 0 {
			known := make(map[string]bool, len(previous))
			for _, id := range previous {
				known[id] = true
			}
			for _, id := range models {
				if !known[id] {
					change = catalogChange{status: "added", addedAt: m.now().UnixMilli()}
					break
				}
			}
		}
	case errors.Is(fetchErr, gatewaymodels.ErrAccessDenied):
		// Invalidate the old list so a later timeout cannot resurrect it.
		models = nil
	case recorded.DesktopCatalog != nil && len(recorded.DesktopCatalog.Models) == 0:
		return "", 0, ErrClaudeModelsUnavailable
	case errors.Is(fetchErr, gatewaymodels.ErrDiscoveryUnsupported) && recorded.DesktopCatalog != nil && !recorded.DesktopCatalog.ConfiguredOnly && recorded.DesktopCatalog.ProfileVersion == profile.Version:
		models = slices.Clone(recorded.DesktopCatalog.Models)
		change.status = "cached"
	case errors.Is(fetchErr, gatewaymodels.ErrDiscoveryUnsupported) ||
		((errors.Is(fetchErr, gatewaymodels.ErrUnavailable) || errors.Is(fetchErr, context.DeadlineExceeded)) &&
			len(profile.DesktopModels) > 0 && (recorded.DesktopCatalog == nil || recorded.DesktopCatalog.ConfiguredOnly)):
		configuredOnly = true
		models = nil
		for _, id := range append(slices.Clone(profile.DesktopModels), profile.Model) {
			if gatewaymodels.ClaudeModelID(id) && !slices.Contains(models, id) {
				models = append(models, id)
			}
		}

	default:
		// Only a successful check on this credential revision can supply a
		// fallback. A changed key, the initial UI selections and an empty
		// server response are not evidence that the models are available.
		cache := recorded.DesktopCatalog
		if cache == nil || cache.ProfileVersion != profile.Version || cache.ConfiguredOnly || len(cache.Models) == 0 {
			return "", 0, ErrClaudeModelsUnavailable
		}
		models = slices.Clone(cache.Models)
		change.status = "cached"
	}
	if i := slices.Index(models, profile.Model); i > 0 {
		copy(models[1:i+1], models[:i])
		models[0] = profile.Model
	}
	catalog := &claudeDesktopCatalog{ProfileVersion: profile.Version, Models: models, ConfiguredOnly: configuredOnly}
	plan, err := m.planGlobalLocked(ctx, target, installationID, PlanTypeSwitchGlobal, nil, catalog)
	if err != nil {
		return "", 0, ErrClaudeModelSetup
	}
	pending := m.plans[plan.PlanID]
	delete(m.plans, plan.PlanID)
	if plan.Action != ActionNone {
		if _, err := m.executeGlobalLocked(ctx, pending); err != nil {
			return "", 0, ErrClaudeModelSetup
		}
	}
	if (fetchErr == nil && change.status != "cached_empty") || errors.Is(fetchErr, gatewaymodels.ErrAccessDenied) {
		m.savePicker(target, profile, nil, nil, models)
	}
	if errors.Is(fetchErr, gatewaymodels.ErrAccessDenied) {
		return "", 0, gatewaymodels.ErrAccessDenied
	}
	if len(models) == 0 {
		if errors.Is(fetchErr, gatewaymodels.ErrDiscoveryUnsupported) {
			return "", 0, ErrClaudeModelsUnconfigured
		}
		return "", 0, ErrClaudeModelsEmpty
	}
	return change.status, change.addedAt, nil
}

// claudeDesktopLibraryDir is the config library under the platform's
// Claude-3p root (desktop_paths_other.go / desktop_paths_windows.go, which
// also hold the credential helper's location and how it is written).
func (m *Manager) claudeDesktopLibraryDir() string {
	return filepath.Join(m.claudeDesktopSupportRoot(), claudeDesktopLibraryDir)
}

func (m *Manager) claudeDesktopConfigPath() string {
	return filepath.Join(m.claudeDesktopLibraryDir(), ReadyAgentClaudeDesktopConfigID+".json")
}

func (m *Manager) claudeDesktopMetaPath() string {
	return filepath.Join(m.claudeDesktopLibraryDir(), claudeDesktopMetaFile)
}

// A persisted choice of Claude.ai overrides the active gateway entry. An
// absent preference already follows the config library, including on a clean
// installation. Only edit an explicit choice and preserve all other preferences.
func (m *Manager) claudeModeChange(from, to string) (*extraFile, error) {
	path := filepath.Join(m.claudeDesktopSupportRoot(), "claude_desktop_config.json")
	before, err := m.snapshot(path, false)
	if err != nil || !before.Exists {
		return nil, err
	}
	root, err := decodeJSONObject(before.Bytes)
	if err != nil {
		return nil, ErrGlobalParseFailed
	}
	if root["deploymentMode"] != from {
		return nil, nil
	}
	root["deploymentMode"] = to
	desired, err := encodeJSONObject(root)
	return &extraFile{Path: path, Before: before, Desired: desired}, err
}

// renderClaudeDesktopConfig is the full content of ReadyAgent's library entry.
func (m *Manager) renderClaudeDesktopConfig(profile GatewayProfile) ([]byte, error) {
	if strings.TrimSpace(profile.Model) == "" {
		return nil, ErrProfileUnavailable
	}
	root := map[string]any{
		"inferenceProvider":               "gateway",
		"inferenceGatewayBaseUrl":         profile.BaseURL,
		"inferenceCredentialKind":         "helper-script",
		"inferenceCredentialHelper":       m.claudeDesktopHelperPath(),
		"inferenceCredentialHelperTtlSec": claudeDesktopHelperTTLSeconds,
		"chatTabEnabled":                  true,
		"modelDiscoveryEnabled":           true,
		// Not part of the managed region on purpose: an entry written before
		// these keys existed is "upgrade available" (the App rewrites it in the
		// background), never "drifted".
		"deploymentDisplayName":     readyagentClaudeDesktopDeploymentName,
		"deploymentDisplaySubtitle": readyagentClaudeDesktopDeploymentSubtitle,
	}
	if m.manageClaudeUpdates {
		root["disableAutoUpdates"] = true
	}
	if len(profile.DesktopModels) > 0 {
		models := make([]map[string]string, 0, len(profile.DesktopModels))
		for _, id := range profile.DesktopModels {
			models = append(models, map[string]string{"name": id})
		}
		root["inferenceModels"] = models
	}
	return encodeJSONObject(root)
}

// claudeDesktopService reports whether ReadyAgent's library entry routes to the
// ReadyAgent gateway through the Bridge helper. Whether the entry is the applied
// one is checked separately against _meta.json.
func (m *Manager) claudeDesktopService(content []byte) (string, error) {
	root, err := decodeJSONObject(content)
	if err != nil {
		return ServiceUnknown, err
	}
	provider, _ := root["inferenceProvider"].(string)
	baseURL, _ := root["inferenceGatewayBaseUrl"].(string)
	helper, _ := root["inferenceCredentialHelper"].(string)
	if provider == "gateway" && m.isReadyAgentGateway(TargetClaudeDesktop, baseURL) && helper == m.claudeDesktopHelperPath() {
		return ServiceReadyAgent, nil
	}
	return ServiceOfficial, nil
}

// claudeDesktopApplied reports whether _meta.json points at ReadyAgent's entry.
func (m *Manager) claudeDesktopApplied() bool {
	meta, err := m.snapshot(m.claudeDesktopMetaPath(), false)
	if err != nil || !meta.Exists {
		return false
	}
	return claudeDesktopEntrySelected(meta)
}

func claudeDesktopEntrySelected(meta fileSnapshot) bool {
	root, err := decodeJSONObject(meta.Bytes)
	return err == nil && root["appliedId"] == ReadyAgentClaudeDesktopConfigID
}

func emptyClaudeDesktopLibrary(content []byte) bool {
	root, err := decodeJSONObject(content)
	entries, ok := root["entries"].([]any)
	return err == nil && ok && len(entries) == 0 && root["appliedId"] == ""
}

// claudeDesktopFingerprint covers the managed keys of ReadyAgent's entry.
func claudeDesktopFingerprint(content []byte) (string, error) {
	return claudeDesktopKeysFingerprint(content, claudeDesktopManagedKeys)
}

func sameClaudeDesktopConnection(before, after []byte) bool {
	keys := slices.DeleteFunc(slices.Clone(claudeDesktopManagedKeys), func(key string) bool { return key == "inferenceModels" })
	oldHash, oldErr := claudeDesktopKeysFingerprint(before, keys)
	newHash, newErr := claudeDesktopKeysFingerprint(after, keys)
	return oldErr == nil && newErr == nil && oldHash == newHash
}

func claudeDesktopKeysFingerprint(content []byte, keys []string) (string, error) {
	root, err := decodeJSONObject(content)
	if err != nil {
		return "", ErrGlobalParseFailed
	}
	type entry struct {
		Key     string `json:"key"`
		Present bool   `json:"present"`
		Value   any    `json:"value"`
	}
	entries := make([]entry, 0, len(keys))
	for _, key := range keys {
		value, present := root[key]
		if !present {
			value = nil
		}
		entries = append(entries, entry{Key: key, Present: present, Value: value})
	}
	encoded, err := json.Marshal(entries)
	if err != nil {
		return "", ErrGlobalParseFailed
	}
	return digest(encoded), nil
}

// claudeDesktopMetaSwitch computes _meta.json with ReadyAgent's entry present and
// applied, preserving every other field and entry.
func (m *Manager) claudeDesktopMetaSwitch(before fileSnapshot) ([]byte, claudeDesktopOriginal, error) {
	root := map[string]any{}
	original := claudeDesktopOriginal{MetaExisted: before.Exists}
	if before.Exists {
		decoded, err := decodeJSONObject(before.Bytes)
		if err != nil {
			return nil, original, ErrGlobalParseFailed
		}
		root = decoded
		original.PreviousAppliedID, _ = root["appliedId"].(string)
		if original.PreviousAppliedID == ReadyAgentClaudeDesktopConfigID {
			// Re-switching (or adopting) an index that already applies ReadyAgent's
			// entry: restore must never point back at it.
			original.PreviousAppliedID = ""
		}
	}
	entries, _ := root["entries"].([]any)
	if _, exists := root["entries"]; exists && entries == nil {
		return nil, original, ErrGlobalParseFailed
	}
	found := false
	for _, item := range entries {
		entry, ok := item.(map[string]any)
		if !ok {
			return nil, original, ErrGlobalParseFailed
		}
		if id, _ := entry["id"].(string); id == ReadyAgentClaudeDesktopConfigID {
			entry["name"] = readyagentClaudeDesktopConfigName
			found = true
		}
	}
	if !found {
		entries = append(entries, map[string]any{"id": ReadyAgentClaudeDesktopConfigID, "name": readyagentClaudeDesktopConfigName})
	}
	root["entries"] = entries
	root["appliedId"] = ReadyAgentClaudeDesktopConfigID
	content, err := encodeJSONObject(root)
	return content, original, err
}

// claudeDesktopMetaRestore computes _meta.json without ReadyAgent's entry, with
// appliedId pointing back at what it was (or the first remaining entry). It
// reports removeFile when nothing is left and ReadyAgent created the file.
func (m *Manager) claudeDesktopMetaRestore(item globalManifest, now fileSnapshot) (content []byte, removeFile bool, err error) {
	var original claudeDesktopOriginal
	if err := json.Unmarshal(item.Original, &original); err != nil {
		return nil, false, ErrGlobalNotSwitched
	}
	if !now.Exists {
		return nil, false, nil
	}
	root, err := decodeJSONObject(now.Bytes)
	if err != nil {
		return nil, false, ErrGlobalParseFailed
	}
	entries, _ := root["entries"].([]any)
	kept := make([]any, 0, len(entries))
	previousStillThere := false
	for _, item := range entries {
		entry, ok := item.(map[string]any)
		if !ok {
			return nil, false, ErrGlobalParseFailed
		}
		id, _ := entry["id"].(string)
		if id == ReadyAgentClaudeDesktopConfigID {
			continue
		}
		if id == original.PreviousAppliedID && id != "" {
			previousStillThere = true
		}
		kept = append(kept, entry)
	}
	if len(kept) == 0 && !original.MetaExisted {
		return nil, true, nil
	}
	root["entries"] = kept
	applied, _ := root["appliedId"].(string)
	if applied == ReadyAgentClaudeDesktopConfigID || applied == "" {
		switch {
		case previousStillThere:
			root["appliedId"] = original.PreviousAppliedID
		case len(kept) > 0:
			first, _ := kept[0].(map[string]any)
			root["appliedId"], _ = first["id"].(string)
		default:
			root["appliedId"] = ""
		}
	}
	content, err = encodeJSONObject(root)
	return content, false, err
}

var errClaudeDesktopMetaChanged = errors.New("configuration: claude desktop config library changed")
