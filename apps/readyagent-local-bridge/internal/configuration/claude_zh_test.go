package configuration

import (
	"encoding/json"
	"testing"
)

func TestClaudeLocalizedUpdatePolicyKeepsCredentialHelper(t *testing.T) {
	m := &Manager{homeDir: t.TempDir()}
	p := GatewayProfile{BaseURL: "https://gateway.example", Model: "claude-test", DesktopModels: []string{"claude-test"}}
	previous, err := m.renderClaudeDesktopConfig(p)
	if err != nil {
		t.Fatal(err)
	}
	m.manageClaudeUpdates = true
	next, err := m.renderClaudeDesktopConfig(p)
	if err != nil {
		t.Fatal(err)
	}
	var entry map[string]any
	if json.Unmarshal(next, &entry) != nil || entry["disableAutoUpdates"] != true || entry["modelDiscoveryEnabled"] != true || entry["inferenceCredentialKind"] != "helper-script" || entry["inferenceGatewayApiKey"] != nil {
		t.Fatal("unexpected update or credential policy")
	}
	if claudeDesktopDisplayCurrent(TargetClaudeDesktop, previous, next) {
		t.Fatal("old profile skipped migration")
	}
	if !claudeDesktopDisplayCurrent(TargetClaudeDesktop, next, next) {
		t.Fatal("migration loops")
	}
}
