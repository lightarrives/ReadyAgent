package diagnostics

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func TestHistoryPrivateBoundedAndCorrelated(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("READYAGENT_TRACE_ID", "0123456789abcdef01234567")
	rec := NewPersistentRecorder("1.0.1", nil, filepath.Join(dir, "diagnostics.json"))
	rec.Trace("initialize", "1.0.22")
	path := filepath.Join(dir, "personal-name", "sk-example", "codex")
	rec.Installation("codex_cli", "official", path, "0.177.3")
	rec.Trace("config.plan", "")
	rec.Probe("catalog.parse", path, errors.New("sk-example"))
	if _, err := os.Stat(filepath.Join(dir, "errors")); !os.IsNotExist(err) {
		t.Fatal("history written on success")
	}
	for range historyLimit + 4 {
		rec.RecordDetail("codex_cli", "config", "plan", "LCT-CODEX_CLI-CONFIG-CATALOG_PARSE_FAILED", "sk-example")
	}
	entries, err := os.ReadDir(filepath.Join(dir, "errors"))
	if err != nil || len(entries) != historyLimit {
		t.Fatalf("history: %d, %v", len(entries), err)
	}
	for _, e := range entries {
		info, _ := e.Info()
		if runtime.GOOS != "windows" && info.Mode().Perm() != 0600 || info.Size() > 64<<10 {
			t.Fatal("unsafe history file")
		}
		raw, err := os.ReadFile(filepath.Join(dir, "errors", e.Name()))
		if err != nil || !json.Valid(raw) {
			t.Fatal("unreadable report")
		}
		for _, want := range []string{"config.plan", "catalog.parse", "1.0.22", "0.177.3", "0123456789abcdef01234567", "history_test.go", "CATALOG_PARSE_FAILED", "ParentMode"} {
			if !strings.Contains(string(raw), want) {
				t.Errorf("missing %s", want)
			}
		}
		for _, secret := range []string{"personal-name", "sk-example", dir} {
			if strings.Contains(string(raw), secret) {
				t.Fatal("sensitive input persisted")
			}
		}
	}
}
