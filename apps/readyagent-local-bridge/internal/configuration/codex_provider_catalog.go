package configuration

import (
	"encoding/json"
	"slices"
	"strconv"
	"strings"
	"unicode"
)

// Use a model's bundled metadata when available. Relays can also serve text
// models unknown to the installed Codex, including provider-specific aliases.
func providerCodexCatalog(catalogs []versionedCodexCatalog, ids []string, selected string) ([]byte, error) {
	entries, _ := bundledCodexEntries(catalogs)
	seen := make(map[string]bool)
	models := make([]map[string]any, 0, len(ids))
	ordered := ids
	if slices.Contains(ids, selected) {
		ordered = append([]string{selected}, ids...)
	}
	for _, id := range ordered {
		if seen[id] || !codexTextModel(id) {
			continue
		}
		seen[id] = true
		model := entries[id]
		if model == nil {
			model = genericCodexModel(id)
		}
		if model["visibility"] != "list" {
			continue
		} // internal Codex task models
		model["supported_in_api"] = true
		model["priority"] = len(models) + 1
		models = append(models, model)
	}
	if len(models) == 0 {
		return nil, errCodexCatalogDisabled
	}
	return json.Marshal(map[string]any{"models": models})
}

func genericCodexModel(id string) map[string]any {
	return map[string]any{
		"slug": id, "display_name": id, "description": id, "visibility": "list",
		"input_modalities": []string{"text"}, "supported_reasoning_levels": []string{},
		"shell_type": "shell_command", "base_instructions": "You are a coding assistant.",
		"supports_reasoning_summaries": false, "supports_parallel_tool_calls": false,
		"support_verbosity": false, "default_reasoning_summary": "none",
		"truncation_policy":            map[string]any{"mode": "tokens", "limit": 10000},
		"experimental_supported_tools": []string{}, "prefer_websockets": false,
	}
}

// Match the non-text families filtered by ReadyAgent's model service picker.
func codexTextModel(id string) bool {
	if id == "" || strings.ContainsFunc(id, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsControl(r) }) {
		return false
	}
	lower := strings.ToLower(id)
	for _, marker := range []string{"rerank", "embed", "bge-", "bce-", "gte-", "whisper", "tts", "speech", "audio", "voice", "musicgen", "dall-e", "dalle", "stable-diffusion", "sdxl", "sd3", "flux", "midjourney", "kolors", "cogview", "klein", "wanx", "t2i", "i2i", "image", "img", "video", "sora", "runway", "wan2.", "t2v", "i2v"} {
		if strings.Contains(lower, marker) {
			return false
		}
	}
	return true
}

// A fresh selection uses the provider's default. A refresh may keep a model
// the user picked inside Codex while that key still has access to it.
func withProviderModel(config []byte, models []string, keep bool) []byte {
	lines := strings.Split(string(config), "\n")
	for i, line := range lines {
		if codexTableHeader.MatchString(line) {
			break
		}
		if !codexTopLevelModel.MatchString(line) {
			continue
		}
		current := codexLineValue(line)
		if current == models[0] || keep && slices.Contains(models, current) {
			return config
		}
		lines[i] = "model = " + strconv.Quote(models[0])
		return []byte(strings.Join(lines, "\n"))
	}
	return []byte("model = " + strconv.Quote(models[0]) + "\n" + string(config))
}
