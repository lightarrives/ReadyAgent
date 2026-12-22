package configuration

import (
	"context"
	"errors"
	"os"
	"strings"
	"testing"
)

func TestCleanCodexSwitchToDeepSeek(t *testing.T) {
	f := newCatalogFixture(t)
	profile := CodexProfile(GatewayProfile{Version: testProfile, BaseURL: "https://api.deepseek.com", Model: "deepseek-chat"})
	f.manager.profiles[EnvironmentProd][TargetCodexCLI] = profile
	ids := []string{"deepseek-v4-pro", "deepseek-flash", "deepseek-reasoner", "gpt-other"}
	f.manager.gatewayModelIDs = func(_ context.Context, _ string, base string) ([]string, error) {
		if base != profile.BaseURL {
			t.Fatalf("unexpected model source %q", base)
		}
		return ids, nil
	}

	f.switchTo(t, TargetCodexCLI)
	config := string(mustReadFile(t, f.codexPath))
	if !strings.Contains(config, `model = "deepseek-flash"`) || !strings.Contains(config, profile.BaseURL) {
		t.Fatal("default model or provider was not applied")
	}
	path := codexCatalogLineValue([]byte(config))
	content := mustReadFile(t, path)
	models, err := decodeCodexCatalog(content)
	if err != nil || len(models) != 2 || models[0]["slug"] != profile.Model || models[1]["slug"] != "deepseek-v4-pro" {
		t.Fatalf("wrong model picker: %s", content)
	}
	for _, old := range []string{"gpt-5.6-luna", "deepseek-chat", "deepseek-v4-pro"} {
		before := strings.Replace(config, `model = "deepseek-flash"`, `model = "`+old+`"`, 1)
		mustWriteFile(t, f.codexPath, []byte(before), 0600)
		if err := f.manager.RefreshGlobalModelCatalog(context.Background(), TargetCodexCLI); err != nil {
			t.Fatal(err)
		}
		expected := config
		if old == "deepseek-v4-pro" {
			expected = before
		}
		if updated := string(mustReadFile(t, f.codexPath)); updated != expected {
			t.Fatalf("wrong default after refresh from %s", old)
		}
	}
	config = string(mustReadFile(t, f.codexPath))
	ids = nil
	if err := f.manager.RefreshGlobalModelCatalog(context.Background(), TargetCodexCLI); !errors.Is(err, ErrValidationFailed) {
		t.Fatalf("empty refresh: %v", err)
	}
	if string(mustReadFile(t, path)) != string(content) || string(mustReadFile(t, f.codexPath)) != config {
		t.Fatal("failed refresh replaced the working catalog")
	}
	f.restore(t, TargetCodexCLI)
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("restore did not remove the managed catalog")
	}
	if p := CodexProfile(GatewayProfile{BaseURL: "https://relay.example/v1", Model: "deepseek-chat"}); p.Model != "deepseek-chat" {
		t.Fatal("changed a model alias on another provider")
	}
}

func TestCodexPickerTracksSelectedProviderAndKey(t *testing.T) {
	f := newCatalogFixture(t)
	ctx := context.Background()
	original := "model = \"original-model\"\n"
	mustWriteFile(t, f.codexPath, []byte(original), 0600)
	var profile GatewayProfile
	var ids []string
	f.manager.resolveAuthorization = func(context.Context, string) (AuthorizationProfile, error) {
		return AuthorizationProfile{Environment: EnvironmentProd, ProfileVersion: profile.Version}, nil
	}
	f.manager.gatewayModelIDs = func(_ context.Context, _ string, base string) ([]string, error) {
		if base != profile.BaseURL {
			t.Fatalf("queried previous provider %s", base)
		}
		return ids, nil
	}
	selectProvider := func(base, revision, model string, available ...string) {
		t.Helper()
		profile = CodexProfile(GatewayProfile{Version: revision, BaseURL: base, Model: model})
		f.manager.profiles[EnvironmentProd][TargetCodexCLI] = profile
		ids = available
		f.switchTo(t, TargetCodexCLI)
		// Before discovery, only this revision's selected model may appear.
		rows, err := decodeCodexCatalog(mustReadFile(t, f.manager.codexCatalogPath()))
		if err != nil || len(rows) != 1 || rows[0]["slug"] != profile.Model {
			t.Fatal("bootstrap picker retained the previous provider or key")
		}
		if err := f.manager.RefreshGlobalModelCatalog(ctx, TargetCodexCLI); err != nil {
			t.Fatal(err)
		}
	}
	assertPicker := func(want ...string) {
		t.Helper()
		raw := mustReadFile(t, f.codexPath)
		models, err := decodeCodexCatalog(mustReadFile(t, codexCatalogLineValue(raw)))
		if err != nil || len(models) != len(want) || !strings.Contains(string(raw), "model = \""+want[0]+"\"\n") {
			t.Fatalf("default or picker mismatch: wanted %v", want)
		}
		for i, entry := range models {
			if entry["slug"] != want[i] || entry["visibility"] != "list" {
				t.Fatalf("model %d: got %v want %s", i, entry["slug"], want[i])
			}
		}
	}
	selectProvider("https://api.deepseek.com", "byok-one", "deepseek-chat", "deepseek-v4-pro", "deepseek-flash")
	assertPicker("deepseek-flash", "deepseek-v4-pro")
	const relay = "https://api.beeaicloud.com/v1"
	selectProvider(relay, "byok-two", "qwen/coder", "gpt-5.6-luna", "qwen/coder", "qwen/coder", "gpt-image-1", "text-embedding-3", "codex-auto-review")
	assertPicker("qwen/coder", "gpt-5.6-luna")
	// Even at the same URL two keys can share a model but have different defaults.
	selectProvider(relay, "byok-three", "new-provider-default", "qwen/coder", "new-provider-default")
	assertPicker("new-provider-default", "qwen/coder")
	ids = []string{"fresh-model", "image-gen"}
	if err := f.manager.RefreshGlobalModelCatalog(ctx, TargetCodexCLI); err != nil {
		t.Fatal(err)
	}
	assertPicker("fresh-model")
	ids = nil
	if err := f.manager.RefreshGlobalModelCatalog(ctx, TargetCodexCLI); !errors.Is(err, ErrValidationFailed) {
		t.Fatalf("unavailable catalog: %v", err)
	}
	assertPicker("fresh-model")
	f.restore(t, TargetCodexCLI)
	if got := string(mustReadFile(t, f.codexPath)); got != original {
		t.Fatalf("restore: %s", got)
	}
}
