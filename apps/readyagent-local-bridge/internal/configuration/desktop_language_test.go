package configuration

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestCodexDesktopLanguagePreservesTOML(t *testing.T) {
	for _, text := range []string{
		"", "# comment without final newline", "[desktop]", "[desktop]\r\nother = true\r\n[profile]\r\nx=1\r\n",
		"[ 'desktop' ] # note\n'localeOverride' = 'en-US' # old\n[desktop.child]\nx=1",
		"desktop.foo = 1\n", "desktop.localeOverride = 'en'\n", "desktop={}", "desktop={foo=1}", "desktop={localeOverride='en-US',other=2}",
		"instructions = '''\n[desktop]\nlocaleOverride = 'not a setting'\n'''\n[projects.foo]\nlocaleOverride='en-US'\n",
	} {
		t.Run(text, func(t *testing.T) {
			out, err := codexChinese([]byte(text))
			if err != nil || !bytes.Contains(out, []byte("zh-CN")) {
				t.Fatalf("%v: %q", err, out)
			}
			for _, s := range []string{"# old", "other = true", "not a setting", "[projects.foo]\nlocaleOverride='en-US'", "foo=1", "# note", "other=2", "\r\n"} {
				if strings.Contains(text, s) && !strings.Contains(string(out), s) {
					t.Fatalf("lost %q in %q", s, out)
				}
			}
			if second, err := codexChinese(out); second != nil || err != nil {
				t.Fatal("second edit", err)
			}
		})
	}
	for _, text := range []string{"[desktop\n", "[desktop]\nlocaleOverride = []", "[desktop]\n[desktop]"} {
		if next, err := codexChinese([]byte(text)); next != nil || err == nil {
			t.Fatalf("invalid input %q changed", text)
		}
	}
}

func TestDesktopLanguageMigration(t *testing.T) {
	f := newGlobalFixture(t)
	m := f.manager
	t.Setenv("APPDATA", filepath.Join(m.homeDir, "AppData", "Roaming"))
	t.Setenv("LOCALAPPDATA", filepath.Join(m.homeDir, "AppData", "Local"))
	m.EnsureDesktopLanguage(TargetClaudeCLI)
	m.EnsureDesktopLanguage(TargetCodexCLI)
	m.EnsureDesktopLanguage("workbuddy_desktop")
	if _, err := os.Stat(f.codexPath); !os.IsNotExist(err) {
		t.Fatal("unexpected Codex write")
	}
	m.EnsureDesktopLanguage(TargetCodexDesktop)
	if got, e := codexLocale(mustReadFile(t, f.codexPath)); e != nil || got != "zh-CN" {
		t.Fatal(got, e)
	}
	for _, dir := range m.claudeLanguageRoots() {
		if _, err := os.Stat(filepath.Join(dir, "config.json")); !os.IsNotExist(err) {
			t.Fatal("unrelated Claude write")
		}
	}
	path := filepath.Join(m.claudeDesktopSupportRoot(), "config.json")
	mustWriteFile(t, path, []byte(`{"locale":"en-US","unknown":{"id":9007199254740993}}`), 0600)
	m.EnsureDesktopLanguage(TargetClaudeDesktop)
	for _, dir := range m.claudeLanguageRoots() {
		cfg, e := decodeJSONObject(mustReadFile(t, filepath.Join(dir, "config.json")))
		if e != nil || cfg["locale"] != "zh-Hans" {
			t.Fatal("missing Claude locale", dir, e)
		}
	}
	if !bytes.Contains(mustReadFile(t, path), []byte("9007199254740993")) {
		t.Fatal("lost Claude precision")
	}
	for _, p := range []string{path, f.codexPath} {
		change := `{"locale":"en-US"}`
		if p == f.codexPath {
			change = "[desktop]\nlocaleOverride='en-US'\n"
		}
		mustWriteFile(t, p, []byte(change), 0600)
		m.EnsureDesktopLanguage(TargetClaudeDesktop)
		m.EnsureDesktopLanguage(TargetCodexDesktop)
		if string(mustReadFile(t, p)) != change {
			t.Fatal("manual override lost", p)
		}
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	m.EnsureDesktopLanguage(TargetClaudeDesktop)
	if !bytes.Contains(mustReadFile(t, path), []byte("zh-Hans")) {
		t.Error("missing fresh profile")
	}
}
func TestDesktopLanguageInvalidAndManual(t *testing.T) {
	f := newGlobalFixture(t)
	m := f.manager
	t.Setenv("APPDATA", filepath.Join(m.homeDir, "AppData", "Roaming"))
	t.Setenv("LOCALAPPDATA", filepath.Join(m.homeDir, "AppData", "Local"))
	path := filepath.Join(m.claudeDesktopSupportRoot(), "config.json")
	mustWriteFile(t, path, []byte("{bad"), 0600)
	m.EnsureDesktopLanguage(TargetClaudeDesktop)
	if string(mustReadFile(t, path)) != "{bad" {
		t.Fatal("overwrote invalid file")
	}
	mustWriteFile(t, path, []byte("{}"), 0600)
	m.EnsureDesktopLanguage(TargetClaudeDesktop)
	if !bytes.Contains(mustReadFile(t, path), []byte("zh-Hans")) {
		t.Fatal("did not retry")
	}
	const other = "[desktop]\nlocaleOverride='ja-JP'\n"
	mustWriteFile(t, f.codexPath, []byte(other), 0600)
	m.EnsureDesktopLanguage(TargetCodexDesktop)
	if string(mustReadFile(t, f.codexPath)) != other {
		t.Fatal("non-English preference changed")
	}
}
func TestDesktopLanguageSurvivesReswitchAndRestore(t *testing.T) {
	f := newGlobalFixture(t)
	mustWriteFile(t, f.codexPath, []byte("model = 'test'\n"), 0600)
	f.switchTo(t, TargetCodexCLI)
	f.manager.EnsureDesktopLanguage(TargetCodexDesktop)
	changed := strings.Replace(string(mustReadFile(t, f.codexPath)), "requires_openai_auth = false", "requires_openai_auth = true", 1)
	mustWriteFile(t, f.codexPath, []byte(changed), 0600)
	f.switchTo(t, TargetCodexCLI)
	f.restore(t, TargetCodexCLI)
	got := string(mustReadFile(t, f.codexPath))
	if !strings.Contains(got, "zh-CN") || !strings.Contains(got, "model = 'test'") || strings.Contains(got, "readyagent_ai_managed") {
		t.Fatal(got)
	}
}
