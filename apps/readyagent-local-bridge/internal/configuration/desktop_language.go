package configuration

import (
	"bytes"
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
	apply := func(id, path string, render func([]byte) ([]byte, error)) {
		if err := m.seedLanguage(m.manifestPath(id+".language-v1"), path, render); err != nil && m.traceProbe != nil {
			m.traceProbe("desktop.language", path, err)
		}
	}
	if target == TargetCodexDesktop {
		path := m.globalConfigPath(target)
		apply(target, path, codexChinese)
		// Check on every detection, even after the one-time locale migration.
		// Upgrades may recreate the renderer cache. Never override a later opt-out.
		if m.wantsCodexChinese() {
			root := m.codexLocaleRoot()
			if err := m.ensureCodexLocale(root); err != nil && m.traceProbe != nil {
				m.traceProbe("desktop.localeCache", root, err)
			}
		}
		return
	}
	// Claude keeps separate Electron preferences for official and gateway mode.
	for id, root := range m.claudeLanguageRoots() {
		apply(target+"."+id, filepath.Join(root, "config.json"), claudeChinese)
	}
}

func (m *Manager) wantsCodexChinese() bool {
	current, err := m.snapshot(m.globalConfigPath(TargetCodexDesktop), false)
	if err != nil || !current.Exists {
		return false
	}
	locale, err := codexLocale(current.Bytes)
	return err == nil && locale == "zh-CN"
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

func codexChinese(data []byte) ([]byte, error) {
	current, err := codexLocale(data)
	if err != nil || !defaultEnglish(current) {
		return nil, err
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
		if got, err := codexLocale(out); err != nil || got != "zh-CN" {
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
		return edit(start, start+int(value.Raw.Length), `"zh-CN"`)
	}
	if parser.Error() != nil {
		return nil, ErrGlobalParseFailed
	}
	if dotted {
		return edit(0, 0, "desktop."+assignment+nl)
	}
	prefix := ""
	if insert < 0 {
		insert = len(data)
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
