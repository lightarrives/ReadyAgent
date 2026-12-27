package configuration

import (
	"bytes"
	"encoding/json"
	"path/filepath"
	"strings"

	"github.com/pelletier/go-toml/v2"
	"github.com/pelletier/go-toml/v2/unstable"
)

// EnsureDesktopLanguage seeds the desktop UI, never the CLI language or prompts.
// A failed migration is retried on the next detection without blocking launch.
func (m *Manager) EnsureDesktopLanguage(target string) {
	if target != TargetCodexDesktop && target != TargetClaudeDesktop {
		return
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	// Discovery also runs on installation and before an official launch.
	// A saved API key alone does not imply an active third-party service.
	if target == TargetCodexDesktop {
		if err := m.seedManagedCodexLanguage(); err != nil && m.traceProbe != nil {
			m.traceProbe("desktop.language", m.globalConfigPath(target), err)
		}
		return
	}
	status, err := m.globalStatusLocked(target)
	if err != nil || !status.SwitchedByReadyAgent || status.Drifted || status.CurrentService != ServiceReadyAgent {
		return
	}
	scope := "gateway"
	if m.isolatedClaudeDesktop() {
		scope = "localized"
	}
	path := filepath.Join(m.claudeDesktopSupportRoot(), "config.json")
	if err := m.seedLanguage(m.manifestPath(target+"."+scope+".language-v1"), path, claudeChinese); err != nil && m.traceProbe != nil {
		m.traceProbe("desktop.language", path, err)
	}
}

// Only a verified switch owns the shared Codex configuration. Check again
// before the final cache write in case another process restored the account.
func (m *Manager) managedCodexLanguage() (fileSnapshot, fileSnapshot, globalManifest, bool) {
	const target = TargetCodexDesktop
	config, err := m.snapshot(m.globalConfigPath(target), false)
	if err != nil || !config.Exists {
		return fileSnapshot{}, fileSnapshot{}, globalManifest{}, false
	}
	if service, err := m.detectService(target, config.Bytes); err != nil || service != ServiceReadyAgent {
		return fileSnapshot{}, fileSnapshot{}, globalManifest{}, false
	}
	record, err := m.snapshot(m.globalManifestPath(target), false)
	item, ok := decodeGlobalManifest(target, record.Bytes)
	return config, record, item, err == nil && ok && !m.globalDrifted(target, item, config)
}

func (m *Manager) wantsCodexChinese() bool {
	current, _, _, ok := m.managedCodexLanguage()
	if !ok {
		return false
	}
	locale, err := codexLocale(current.Bytes)
	return err == nil && locale == "zh-CN"
}

// The language belongs to this switch, not the machine. Keeping the original
// inside the existing switch record also covers CLI-first and older installations.
type codexLanguageOriginal struct {
	Locale     *string `json:"locale,omitempty"`
	AddedTable bool    `json:"added_table,omitempty"`
}

func (m *Manager) seedManagedCodexLanguage() error {
	const target = TargetCodexDesktop
	config, record, item, ok := m.managedCodexLanguage()
	if !ok {
		return nil
	}
	var original codexGlobalOriginal
	if json.Unmarshal(item.Original, &original) != nil {
		return ErrGlobalParseFailed
	}
	locale, err := codexLocale(config.Bytes)
	if err != nil {
		return err
	}
	if locale == "zh-CN" {
		return m.ensureCodexLocale(m.codexLocaleRoot())
	}
	// CLI-first or legacy switch. A v1 marker may reflect a manual opt-out.
	// Never rewrite a legacy full-file integrity check or guess the old locale.
	if original.Language != nil || !defaultEnglish(locale) || item.ManagedSHA256 == "" {
		return nil
	}
	legacy, err := m.snapshot(m.manifestPath(target+".language-v1"), false)
	if err != nil || legacy.Exists {
		return err
	}
	original.Language = &codexLanguageOriginal{}
	next, err := codexChinese(config.Bytes, original.Language)
	if err != nil || next == nil {
		return err
	}
	if item.AppliedSHA256 == config.SHA256 {
		item.AppliedSHA256 = digest(next)
	}
	item.Original, err = json.Marshal(original)
	if err != nil {
		return err
	}
	raw, err := json.Marshal(item)
	if err != nil {
		return err
	}
	raw = append(raw, '\n')
	// Save the undo information first. Never apply an unrecorded override.
	path := m.globalManifestPath(target)
	if err := m.atomicWriteCAS(path, raw, 0600, record); err != nil {
		return err
	}
	if err := m.atomicWriteCAS(m.globalConfigPath(target), next, fileModeOr(config, 0600), config); err != nil {
		if undo := m.restoreSnapshotCAS(path, snapshotForContent(raw, 0600), record); undo != nil {
			return ErrRollbackFailed
		}
		return err
	}
	return m.ensureCodexLocale(m.codexLocaleRoot())
}

func (m *Manager) seedLanguage(marker, path string, render func([]byte) ([]byte, error)) error {
	done, err := m.snapshot(marker, false)
	if err != nil {
		return err
	}
	current, err := m.snapshot(path, false)
	if err != nil {
		return err
	}
	// Respect later changes (including resetting to system language). A removed
	// profile, e.g. after uninstalling the app, needs a fresh default.
	if done.Exists && current.Exists {
		return nil
	}
	next, err := render(current.Bytes)
	if err != nil {
		return err
	}
	if next != nil {
		if err := m.atomicWriteCAS(path, next, 0600, current); err != nil {
			return err
		}
	}
	if !done.Exists {
		return m.atomicWriteCAS(marker, []byte("{}\n"), 0600, done)
	}
	return nil
}

// Old installations often persist the built-in English default. Keep any
// explicit non-English preference even on the first migration.
func defaultEnglish(v any) bool {
	if v == nil {
		return true
	}
	s, ok := v.(string)
	return ok && (s == "" || strings.EqualFold(s, "en") || strings.EqualFold(s, "en-US"))
}

func claudeChinese(data []byte) ([]byte, error) {
	root := map[string]any{}
	if len(data) > 0 {
		var err error
		root, err = decodeJSONObject(data)
		if err != nil {
			return nil, ErrGlobalParseFailed
		}
	}
	if !defaultEnglish(root["locale"]) {
		return nil, nil
	}
	root["locale"] = "zh-Hans"
	return encodeJSONObject(root)
}

func codexLocale(data []byte) (any, error) {
	var doc map[string]any
	if err := toml.Unmarshal(data, &doc); err != nil {
		return nil, ErrGlobalParseFailed
	}
	if doc["desktop"] == nil {
		return nil, nil
	}
	desktop, ok := doc["desktop"].(map[string]any)
	if !ok {
		return nil, ErrGlobalParseFailed
	}
	if v := desktop["localeOverride"]; v != nil {
		if _, ok := v.(string); !ok {
			return nil, ErrGlobalParseFailed
		}
	}
	return desktop["localeOverride"], nil
}

func codexChinese(data []byte, prior *codexLanguageOriginal) ([]byte, error) {
	current, err := codexLocale(data)
	if err != nil {
		return nil, err
	}
	if current == "zh-CN" {
		v := "zh-CN"
		prior.Locale = &v
		return nil, nil
	}
	return editCodexLanguage(data, prior, false)
}

func editCodexLanguage(data []byte, prior *codexLanguageOriginal, restore bool) ([]byte, error) {
	var want any = "zh-CN"
	if restore {
		current, err := codexLocale(data)
		if err != nil || current != "zh-CN" {
			return data, err // Keep a subsequent manual override.
		}
		want = nil
		if prior.Locale != nil {
			want = *prior.Locale
			if want == current {
				return data, nil
			}
		}
	}
	// Edit only the real TOML token. Comments, multiline prompts, provider
	// tables, and even the ordering of unrelated keys must round-trip.
	nl := "\n"
	if bytes.Contains(data, []byte("\r\n")) {
		nl = "\r\n"
	}
	const assignment = `localeOverride = "zh-CN"`
	edit := func(start, end int, insert string) ([]byte, error) {
		out := append(bytes.Clone(data[:start]), insert...)
		out = append(out, data[end:]...)
		if got, err := codexLocale(out); err != nil || got != want {
			return nil, ErrGlobalParseFailed
		}
		return out, nil
	}
	var parser unstable.Parser
	parser.Reset(data)
	inDesktop, top := false, true
	insert := -1
	dotted := false
	for parser.NextExpression() {
		expr := parser.Expression()
		keys := expr.Key()
		if !keys.Next() {
			continue
		}
		key := keys.Node()
		first := string(key.Data)
		if expr.Kind == unstable.Table || expr.Kind == unstable.ArrayTable {
			top = false
			inDesktop = first == "desktop" && keys.IsLast() && expr.Kind == unstable.Table
			if inDesktop {
				pos := int(key.Raw.Offset)
				insert = len(data)
				if i := bytes.IndexByte(data[pos:], '\n'); i >= 0 {
					insert = pos + i + 1
				}
			}
			continue
		}
		value := expr.Value()
		entry := expr
		inline := false
		if top && first == "desktop" {
			if keys.Next() {
				dotted = true
				if !keys.IsLast() || string(keys.Node().Data) != "localeOverride" {
					continue
				}
			} else if value.Kind == unstable.InlineTable {
				it := value.Children()
				for it.Next() {
					item := it.Node()
					k := item.Key()
					if k.Next() && k.IsLast() && string(k.Node().Data) == "localeOverride" {
						entry, inline = item, true
						value = item.Value()
						break
					}
				}
				if value.Kind == unstable.InlineTable {
					pos := int(value.Raw.Offset) + 1
					suffix := ""
					if value.Child() != nil {
						suffix = ", "
					}
					return edit(pos, pos, assignment+suffix)
				}
			}
		} else if !inDesktop || first != "localeOverride" || !keys.IsLast() {
			continue
		}
		if value.Kind != unstable.String {
			return nil, ErrGlobalParseFailed
		}
		start := int(value.Raw.Offset)
		end := start + int(value.Raw.Length)
		if !restore {
			v := string(value.Data)
			prior.Locale = &v
			return edit(start, end, `"zh-CN"`)
		}
		if prior.Locale != nil {
			encoded, err := json.Marshal(*prior.Locale)
			if err != nil {
				return nil, err
			}
			return edit(start, end, string(encoded))
		}
		// Remove exactly the assignment we inserted. Preserve all sibling
		// settings, including keys added by Codex after the switch.
		k := entry.Key()
		if !k.Next() {
			return nil, ErrGlobalParseFailed
		}
		start = int(k.Node().Raw.Offset)
		if inline {
			left := bytes.TrimRight(data[:start], " \t")
			right := bytes.TrimLeft(data[end:], " \t")
			if len(right) > 0 && right[0] == ',' {
				end = len(data) - len(bytes.TrimLeft(right[1:], " \t"))
			} else if len(left) > 0 && left[len(left)-1] == ',' {
				start = len(left) - 1
			}
		} else if bytes.HasPrefix(data[end:], []byte(nl)) {
			end += len(nl)
			if prior.AddedTable && inDesktop && bytes.HasSuffix(data[:start], []byte("[desktop]"+nl)) {
				var doc map[string]any
				if toml.Unmarshal(data, &doc) == nil {
					if fields, ok := doc["desktop"].(map[string]any); ok && len(fields) == 1 {
						start -= len("[desktop]" + nl)
					}
				}
			}
		}
		return edit(start, end, "")
	}
	if restore || parser.Error() != nil {
		return nil, ErrGlobalParseFailed
	}
	if dotted {
		return edit(0, 0, "desktop."+assignment+nl)
	}
	prefix := ""
	if insert < 0 {
		insert = len(data)
		prior.AddedTable = true
		prefix = "[desktop]" + nl
	}
	if insert > 0 && data[insert-1] != '\n' {
		prefix = nl + prefix
	}
	return edit(insert, insert, prefix+assignment+nl)
}

func sameCodexLocale(a, b []byte) bool {
	l, err := codexLocale(a)
	r, err2 := codexLocale(b)
	return err == nil && err2 == nil && l == r
}
