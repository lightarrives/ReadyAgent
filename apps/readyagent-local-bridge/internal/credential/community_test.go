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

func TestSwitchRollbackIsSessionAndRevisionScoped(t *testing.T) {
	for _, target := range []string{TargetClaudeCLI, TargetCodexCLI} {
		t.Run(target, func(t *testing.T) {
			ctx := context.Background()
			backend := &communityFileBackend{root: t.TempDir()}
			m := &CommunityManager{backend: backend}
			other := &CommunityManager{backend: backend}
			settings := BYOKSettings{TargetID: target, BaseURL: "https://one.example", Model: "demo", APIKey: "test-only", Save: true}
			save := func(manager *CommunityManager) string {
				r, err := manager.Settings(ctx, settings)
				if err != nil {
					t.Fatal(err)
				}
				return r.ProfileVersion
			}
			undo := BYOKSettings{TargetID: target, RollbackRevision: save(m)}
			if _, err := other.Settings(ctx, undo); err == nil {
				t.Fatal("foreign session restored")
			}
			if got, err := m.Settings(ctx, undo); err != nil || got.KeyConfigured {
				t.Fatal("initial write not removed", err)
			}
			old := save(m)
			settings.BaseURL = "https://two.example"
			settings.APIKey = "test-replacement"
			undo.RollbackRevision = save(m)
			if got, err := m.Settings(ctx, undo); err != nil || got.ProfileVersion != old {
				t.Fatal("revision not recovered", err)
			}
			if key, err := m.KeyForProfile(ctx, target, "https://one.example", old); err != nil || key != "test-only" {
				t.Fatal("previous profile not recovered")
			}
			undo.RollbackRevision = save(m)
			newer := save(other)
			if _, err := m.Settings(ctx, undo); err == nil {
				t.Fatal("overwrote a later switch")
			}
			if got, _ := m.Settings(ctx, BYOKSettings{TargetID: target}); got.ProfileVersion != newer {
				t.Fatal("later switch lost")
			}
		})
	}
}
