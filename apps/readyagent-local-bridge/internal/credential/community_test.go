package credential

import (
	"context"
	"errors"
	"testing"
)

func TestDesktopModelDiscoveryUsesTheAppliedProfileKey(t *testing.T) {
	m := &CommunityManager{backend: &memoryItemBackend{}}
	ctx := context.Background()
	settings := BYOKSettings{TargetID: TargetClaudeCLI, BaseURL: "https://one.example", Model: "claude-test", APIKey: "key-one", Save: true}
	first, err := m.Settings(ctx, settings)
	if err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{"key-one", "key-two", ""} {
		check, err := m.Settings(ctx, BYOKSettings{TargetID: TargetClaudeCLI, APIKey: key})
		if err != nil || check.ProfileVersion != first.ProfileVersion ||
			(check.KeyMatches == nil) != (key == "") ||
			(check.KeyMatches != nil && *check.KeyMatches != (key == settings.APIKey)) {
			t.Fatal("read-only key comparison or revision failed")
		}
	}
	settings.APIKey = "key-two"
	second, err := m.Settings(ctx, settings)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := m.KeyForProfile(ctx, TargetClaudeDesktop, settings.BaseURL, first.ProfileVersion); !errors.Is(err, ErrAuthorizationMissing) {
		t.Fatal("stale revision accepted")
	}
	if _, err := m.KeyForProfile(ctx, TargetClaudeDesktop, "https://other.example", second.ProfileVersion); !errors.Is(err, ErrAuthorizationMissing) {
		t.Fatal("wrong gateway accepted")
	}
	if key, err := m.KeyForProfile(ctx, TargetClaudeDesktop, settings.BaseURL, second.ProfileVersion); err != nil || key != settings.APIKey {
		t.Fatal("current desktop key unavailable")
	}
}

func TestCommunityKeyStaysBoundToAddress(t *testing.T) {
	m := &CommunityManager{backend: &memoryItemBackend{}}
	ctx := context.Background()
	settings := BYOKSettings{TargetID: TargetCodexCLI, BaseURL: "https://one.example/v1/", Model: "test-model", APIKey: "test-only-key", Save: true}
	if _, err := m.Settings(ctx, settings); err != nil {
		t.Fatal(err)
	}
	settings.APIKey = ""
	settings.Model = "other-model"
	if _, err := m.Settings(ctx, settings); err != nil {
		t.Fatal("same address must retain key", err)
	}
	settings.BaseURL = "https://two.example/v1"
	if _, err := m.Settings(ctx, settings); !errors.Is(err, ErrInvalidData) {
		t.Fatalf("changed address retained key: %v", err)
	}
	old, err := m.load(ctx, TargetCodexCLI)
	if err != nil || old.BaseURL != "https://one.example/v1" || old.APIKey != "test-only-key" {
		t.Fatal("rejected save changed stored credentials")
	}
	settings.APIKey = "new-test-key"
	if _, err := m.Settings(ctx, settings); err != nil {
		t.Fatal("explicit new key rejected", err)
	}
}
