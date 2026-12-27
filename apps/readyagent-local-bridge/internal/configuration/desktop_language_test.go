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
			out, err := codexChinese([]byte(text), &codexLanguageOriginal{})
			if err != nil || !bytes.Contains(out, []byte("zh-CN")) {
				t.Fatalf("%v: %q", err, out)
			}
			for _, s := range []string{"# old", "other = true", "not a setting", "[projects.foo]\nlocaleOverride='en-US'", "foo=1", "# note", "other=2", "\r\n"} {
				if strings.Contains(text, s) && !strings.Contains(string(out), s) {
					t.Fatalf("lost %q in %q", s, out)
				}
			}
			if second, err := codexChinese(out, &codexLanguageOriginal{}); second != nil || err != nil {
				t.Fatal("second edit", err)
			}
		})
	}
	for _, text := range []string{"[desktop\n", "[desktop]\nlocaleOverride = []", "[desktop]\n[desktop]"} {
		if next, err := codexChinese([]byte(text), &codexLanguageOriginal{}); next != nil || err == nil {
			t.Fatalf("invalid input %q changed", text)
		}
	}
}

func TestDesktopLanguageMigration(t *testing.T) {
	f := newDesktopPickerFixture(t)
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
	m.EnsureDesktopLanguage(TargetClaudeDesktop)
	for _, path := range []string{f.codexPath, m.codexLocaleRoot(), filepath.Join(m.claudeDesktopSupportRoot(), "config.json")} {
		if _, err := os.Stat(path); !os.IsNotExist(err) {
			t.Fatal("official scan wrote", path)
		}
	}
	f.switchTo(t, TargetCodexCLI)
	m.EnsureDesktopLanguage(TargetCodexDesktop)
	if got, e := codexLocale(mustReadFile(t, f.codexPath)); e != nil || got != "zh-CN" {
		t.Fatal(got, e)
	}
	f.switchTo(t, TargetClaudeDesktop)
	path := filepath.Join(m.claudeDesktopSupportRoot(), "config.json")
	mustWriteFile(t, path, []byte(`{"locale":"en-US","unknown":{"id":9007199254740993}}`), 0600)
	m.EnsureDesktopLanguage(TargetClaudeDesktop)
	cfg, e := decodeJSONObject(mustReadFile(t, path))
	if e != nil || cfg["locale"] != "zh-Hans" {
		t.Fatal("missing Claude locale", e)
	}
	stock := filepath.Join(m.homeDir, "Library", "Application Support", "Claude", "config.json")
	if _, err := os.Stat(stock); !os.IsNotExist(err) {
		t.Fatal("touched stock Claude")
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
	f := newDesktopPickerFixture(t)
	m := f.manager
	t.Setenv("APPDATA", filepath.Join(m.homeDir, "AppData", "Roaming"))
	t.Setenv("LOCALAPPDATA", filepath.Join(m.homeDir, "AppData", "Local"))
	path := filepath.Join(m.claudeDesktopSupportRoot(), "config.json")
	f.switchTo(t, TargetClaudeDesktop)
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

func TestDesktopLanguageRevertsOnlyOurOverrideAfterReswitch(t *testing.T) {
	f := newDesktopPickerFixture(t)
	mustWriteFile(t, f.codexPath, []byte("model = 'test'\n"), 0600)
	f.switchTo(t, TargetCodexCLI)
	f.manager.EnsureDesktopLanguage(TargetCodexDesktop)
	changed := strings.Replace(string(mustReadFile(t, f.codexPath)), "requires_openai_auth = false", "requires_openai_auth = true", 1)
	mustWriteFile(t, f.codexPath, []byte(changed), 0600)
	f.switchTo(t, TargetCodexCLI)
	f.restore(t, TargetCodexCLI)
	got := string(mustReadFile(t, f.codexPath))
	if strings.Contains(got, "zh-CN") || !strings.Contains(got, "model = 'test'") || strings.Contains(got, "readyagent_ai_managed") {
		t.Fatal(got)
	}
}

func TestOfficialLanguageUntouched(t *testing.T) {
	for _, locale := range []string{"", "en-US", "zh-CN", "es"} {
		f := newDesktopPickerFixture(t)
		m := f.manager
		data := "model_provider = 'openai'\n"
		if locale != "" {
			data += "[desktop]\nlocaleOverride='" + locale + "'\n"
		}
		mustWriteFile(t, f.codexPath, []byte(data), 0600)
		path := filepath.Join(m.claudeDesktopSupportRoot(), "config.json")
		mustWriteFile(t, path, []byte(`{"locale":"en-US"}`), 0600)
		m.EnsureDesktopLanguage(TargetClaudeDesktop)
		m.EnsureDesktopLanguage(TargetCodexDesktop)
		if string(mustReadFile(t, path)) != `{"locale":"en-US"}` || string(mustReadFile(t, f.codexPath)) != data {
			t.Fatal("official preference changed", locale)
		}
		if _, err := os.Stat(m.codexLocaleRoot()); !os.IsNotExist(err) {
			t.Fatal("wrote official cache")
		}
	}
}

func TestCodexLanguageRoundTrip(t *testing.T) {
	for _, initial := range []string{
		"",
		"[desktop]\nlocaleOverride='ja-JP'\n",
		"[desktop]\nlocaleOverride='zh-CN'\n",
		"[desktop]\nlocaleOverride=''\n",
		"[desktop]\nlocaleOverride='en-US' # old\n",
		"desktop.foo=true\n",
		"desktop={foo=true}\n",
		"desktop={}\n",
		"[desktop]\nother=true\n",
		"desktop.localeOverride='en'\n",
		"desktop={localeOverride='en-US',other=true}\n",
	} {
		t.Run(initial, func(t *testing.T) {
			f := newDesktopPickerFixture(t)
			if initial != "" {
				mustWriteFile(t, f.codexPath, []byte(initial), 0600)
			}
			want, _ := codexLocale([]byte(initial))
			f.switchTo(t, TargetCodexDesktop)
			// The service switch itself must set the language before another scan.
			active := mustReadFile(t, f.codexPath)
			if got, e := codexLocale(active); e != nil || got != "zh-CN" {
				t.Fatalf("active %v %v", got, e)
			}
			mustWriteFile(t, f.codexPath, append(active, []byte("\n[added]\nkeep=true\n")...), 0600)
			f.restore(t, TargetCodexCLI)
			f.manager.EnsureDesktopLanguage(TargetCodexDesktop)
			out := mustReadFile(t, f.codexPath)
			if got, e := codexLocale(out); e != nil || got != want || !bytes.Contains(out, []byte("keep=true")) {
				t.Fatalf("restored %q %v %v", out, got, e)
			}
		})
	}
}

func TestCodexOfficialReopenDoesNotRebuildCache(t *testing.T) {
	f := newDesktopPickerFixture(t)
	m := f.manager
	const target = TargetCodexDesktop
	const before = "[desktop]\nlocaleOverride = 'zh-CN' # user\n"
	mustWriteFile(t, f.codexPath, []byte(before), 0600)
	f.switchTo(t, target)
	m.EnsureDesktopLanguage(target)
	root := m.codexLocaleRoot()
	mustReadFile(t, filepath.Join(root, "statsig-state.json"))
	f.restore(t, target)
	moveFixtureCache(t, f.home, root)
	if _, _, err := m.PrepareCodexDesktop(t.Context(), f.installs[target].InstallationID); err != nil {
		t.Fatal(err)
	}
	m.EnsureDesktopLanguage(target)
	if _, err := os.Stat(root); !os.IsNotExist(err) {
		t.Fatal("restored official session wrote cache")
	}
	if got := string(mustReadFile(t, f.codexPath)); got != before {
		t.Fatalf("official config changed: %q", got)
	}
}

func TestCodexManagedLanguageManualOptOut(t *testing.T) {
	f := newDesktopPickerFixture(t)
	const target = TargetCodexDesktop
	f.switchTo(t, target)
	active := mustReadFile(t, f.codexPath)
	manual := bytes.Replace(active, []byte("zh-CN"), []byte("en-US"), 1)
	mustWriteFile(t, f.codexPath, manual, 0600)
	f.manager.EnsureDesktopLanguage(target)
	if !bytes.Equal(mustReadFile(t, f.codexPath), manual) {
		t.Fatal("reset user preference")
	}
	f.restore(t, target)
	if got, err := codexLocale(mustReadFile(t, f.codexPath)); err != nil || got != "en-US" {
		t.Fatal(got, err)
	}
}

func TestCodexManualSystemLanguageSurvivesDetectionAndRestore(t *testing.T) {
	for _, replacement := range []string{"", `localeOverride = ""`} {
		t.Run("reset-"+replacement, func(t *testing.T) {
			f := newDesktopPickerFixture(t)
			const target = TargetCodexDesktop
			mustWriteFile(t, f.codexPath, []byte("[desktop]\nlocaleOverride = \"en-US\"\n"), 0600)
			f.switchTo(t, target)
			active := mustReadFile(t, f.codexPath)
			manual := bytes.Replace(active, []byte(`localeOverride = "zh-CN"`), []byte(replacement), 1)
			if bytes.Equal(manual, active) {
				t.Fatal("managed language missing")
			}
			mustWriteFile(t, f.codexPath, manual, 0600)
			for range 2 {
				f.manager.EnsureDesktopLanguage(target)
			}
			if !bytes.Equal(mustReadFile(t, f.codexPath), manual) {
				t.Fatal("detection overwrote system language")
			}
			f.restore(t, target)
			want, _ := codexLocale(manual)
			if got, err := codexLocale(mustReadFile(t, f.codexPath)); err != nil || got != want {
				t.Fatal("restore overwrote system language", err)
			}
		})
	}
}

func TestClaudeOfficialReturnLeavesGatewayLanguageAlone(t *testing.T) {
	f := newDesktopPickerFixture(t)
	const target = TargetClaudeDesktop
	path := filepath.Join(f.manager.claudeDesktopSupportRoot(), "config.json")
	f.switchTo(t, target)
	f.manager.EnsureDesktopLanguage(target)
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	f.restore(t, target)
	f.manager.EnsureDesktopLanguage(target)
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("restored official session created gateway preferences")
	}
}
