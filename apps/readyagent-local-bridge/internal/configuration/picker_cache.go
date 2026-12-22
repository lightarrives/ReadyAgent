package configuration

import (
	"bytes"
	"context"
	"encoding/json"
)

// One private, bounded slot per protocol, independent of the official restore
// snapshot. BYOK rotates Version on every save (including a key replacement).
// Never store a credential or a digest of it here.
type pickerCache struct {
	Revision string
	Endpoint string
	Content  json.RawMessage     `json:",omitempty"`
	Record   *codexCatalogRecord `json:",omitempty"`
	Models   []string            `json:",omitempty"`
}

func (m *Manager) pickerPath(target string) string {
	return m.globalManifestPath(target) + ".picker"
}

func (m *Manager) readPicker(target string, profile GatewayProfile) pickerCache {
	var saved pickerCache
	file, err := m.snapshot(m.pickerPath(target), false)
	if err != nil || !file.Exists || json.Unmarshal(file.Bytes, &saved) != nil ||
		profile.Version == "" || saved.Revision != profile.Version || saved.Endpoint != digest([]byte(profile.BaseURL)) {
		return pickerCache{}
	}
	return saved
}

// An unwritable cache must not turn a successful configuration into a failure.
func (m *Manager) savePicker(target string, profile GatewayProfile, content []byte, record *codexCatalogRecord, models []string) {
	path := m.pickerPath(target)
	before, err := m.snapshot(path, false)
	if err != nil {
		return
	}
	encoded, err := json.Marshal(pickerCache{Revision: profile.Version, Endpoint: digest([]byte(profile.BaseURL)), Content: content, Record: record, Models: models})
	if err == nil && !bytes.Equal(before.Bytes, encoded) {
		_ = m.atomicWriteCAS(path, encoded, 0600, before)
	}
}

// A subsequent empty reply must not revive a previously rejected key.
// Only remove the exact snapshot that belonged to this revision.
func (m *Manager) invalidatePicker(target string, profile GatewayProfile) {
	path := m.pickerPath(target)
	before, err := m.snapshot(path, false)
	var saved pickerCache
	if err == nil && before.Exists && json.Unmarshal(before.Bytes, &saved) == nil &&
		saved.Revision == profile.Version && saved.Endpoint == digest([]byte(profile.BaseURL)) {
		_ = m.removeSnapshotCAS(path, before)
	}
}

// PickerModels is a fallback for the employee menu, not a replacement for
// BYOK DesktopModels (the original settings used to identify the provider).
func (m *Manager) PickerModels(target, revision, baseURL string) []string {
	var desktop string
	switch target {
	case TargetCodexCLI:
		desktop = TargetCodexDesktop
	case TargetClaudeCLI:
		desktop = TargetClaudeDesktop
	default:
		return nil
	}
	saved := m.readPicker(desktop, GatewayProfile{Version: revision, BaseURL: baseURL})
	if desktop == TargetClaudeDesktop {
		return saved.Models
	}
	if saved.Record == nil || !saved.Record.ProviderModels || !saved.Record.Enabled || saved.Record.SHA256 != digest(saved.Content) {
		return nil
	}
	rows, err := decodeCodexCatalog(saved.Content)
	if err != nil {
		return nil
	}
	ids := make([]string, 0, len(rows))
	for _, row := range rows {
		ids = append(ids, row["slug"].(string))
	}
	return ids
}

func (m *Manager) switchCatalog(ctx context.Context, profile GatewayProfile, previous globalManifest) codexCatalogResult {
	limit := m.catalogPlanBudget
	if limit <= 0 {
		limit = codexCatalogPlanBudget
	}
	ctx, cancel := context.WithTimeout(ctx, limit)
	defer cancel()
	result := codexCatalogResult{cached: true}
	binaries, ok := m.localCodexExecutables(ctx, true)
	if !ok || len(binaries) == 0 {
		return result.failed(ctx, "CATALOG_DISCOVERY_FAILED")
	}
	for _, exe := range binaries {
		if exe.Path == "" {
			return result.failed(ctx, "CATALOG_RUNTIME_UNAVAILABLE")
		}
	}
	result.Record.Validated = append([]codexCatalogExecutable(nil), binaries...)
	var saved pickerCache
	if previous.ProfileVersion == profile.Version && previous.ModelCatalog != nil && previous.ModelCatalog.Enabled {
		// The live manifest can be newer than the restore cache.
		if file, err := m.snapshot(m.codexCatalogPath(), false); err == nil && file.Exists && file.SHA256 == previous.ModelCatalog.SHA256 {
			saved.Record, saved.Content = previous.ModelCatalog, file.Bytes
		}
	}
	if saved.Record == nil {
		saved = m.readPicker(TargetCodexDesktop, profile)
	}
	ids := profile.DesktopModels
	// The credential store omits oversized picker hints. The user's selected
	// model is still available and belongs to this exact revision.
	if len(ids) == 0 && profile.Model != "" {
		ids = []string{profile.Model}
	}
	if rec := saved.Record; rec != nil && rec.Enabled && rec.ProviderModels && digest(saved.Content) == rec.SHA256 {
		if models, err := decodeCodexCatalog(saved.Content); err == nil {
			ids = make([]string, 0, len(models))
			for _, model := range models {
				ids = append(ids, model["slug"].(string))
			}
			if sameCodexExecutables(binaries, rec.Validated) {
				result.Content, result.Models, result.Record = saved.Content, ids, *rec
				result.Record.PendingAddedAt = 0
				return result
			}
		}
	}
	return m.renderCatalog(ctx, profile, ids, result)
}
