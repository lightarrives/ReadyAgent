package configuration

import (
	"encoding/json"
	"strings"
)

// DeepSeek publishes its own Responses model metadata for Codex. The Chat
// Completions aliases in older ReadyAgent installations belong to the Flash
// family. Only normalize a direct DeepSeek route, never a relay's model IDs.
// https://api-docs.deepseek.com/quick_start/agent_integrations/codex/
func directDeepSeek(base string) bool {
	switch strings.TrimRight(base, "/") {
	case "https://api.deepseek.com", "https://api.deepseek.com/v1":
		return true
	}
	return false
}

func deepSeekResponsesID(id string) string {
	switch id {
	case "deepseek-chat", "deepseek-reasoner", "deepseek-v4-flash", "deepseek-v4-flash-vision-exp":
		return "deepseek-flash"
	}
	return id
}

// CodexProfile applies Codex-specific wire model names while preserving the
// user's original provider selection in ReadyAgent's settings.
func CodexProfile(profile GatewayProfile) GatewayProfile {
	profile.providerCatalog = true
	if directDeepSeek(profile.BaseURL) {
		profile.Model = deepSeekResponsesID(profile.Model)
	}
	return profile
}

func deepSeekCatalog(ids []string, selected string) ([]byte, error) {
	available := map[string]bool{}
	for _, id := range ids {
		available[deepSeekResponsesID(id)] = true
	}
	if selected != "deepseek-flash" && selected != "deepseek-v4-pro" {
		selected = "deepseek-flash"
	}
	var models []map[string]any
	for _, id := range []string{selected, "deepseek-flash", "deepseek-v4-pro"} {
		if !available[id] {
			continue
		}
		delete(available, id)
		name, modalities := "DeepSeek V4 Pro", []string{"text"}
		if id == "deepseek-flash" {
			name, modalities = "DeepSeek Flash", []string{"text", "image"}
		}
		models = append(models, map[string]any{
			"slug": id, "display_name": name, "description": name, "visibility": "list",
			"priority": len(models) + 1, "supported_in_api": true, "input_modalities": modalities,
			"base_instructions": "You are a coding assistant.", "context_window": 1048576,
			"default_reasoning_level": "high", "default_reasoning_summary": "none",
			"supported_reasoning_levels": []map[string]string{
				{"effort": "low", "description": "Low"}, {"effort": "high", "description": "High"}, {"effort": "max", "description": "Maximum"},
			},
			"shell_type": "shell_command", "apply_patch_tool_type": "freeform",
			"supports_reasoning_summaries": true, "supports_parallel_tool_calls": true,
			"support_verbosity": true, "default_verbosity": "low",
			"truncation_policy":            map[string]any{"mode": "tokens", "limit": 10000},
			"experimental_supported_tools": []string{}, "prefer_websockets": false,
		})
	}
	if len(models) == 0 {
		return nil, errCodexCatalogDisabled
	}
	return json.Marshal(map[string]any{"models": models})
}
