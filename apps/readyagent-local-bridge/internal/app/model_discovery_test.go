package app

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/configuration"
	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/diagnostics"
	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/gatewaymodels"
	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/launch"
)

func TestDiscoveryEvidenceInExportedHistory(t *testing.T) {
	for _, tc := range []struct {
		body, outcome string
		status        int
		cached        bool
	}{
		{`{"data":[],"debug":"private-body"}`, "empty_data", 200, false},
		{`{"data":[]}`, "empty_data", 200, true},
		{`{"data":[{"id":"gpt-demo"},{"id":"sk-secret"},{"id":"gpt-fixture-key"}]}`, "no_compatible_models", 200, false},
		{`{"data":[],"has_more":true}`, "invalid_response", 200, false},
		{`{"data":null}`, "invalid_response", 200, false},
		{`{"data":[],"message":"private-body"}`, "access_denied", 403, false},
	} {
		t.Run(tc.outcome, func(t *testing.T) {
			dir := t.TempDir()
			t.Setenv("READYAGENT_TRACE_ID", "0123456789abcdef01234567")
			rec := diagnostics.NewPersistentRecorder("1.0", nil, filepath.Join(dir, "diagnostics.json"))
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Method != "GET" || r.URL.Path != "/private-tenant/v1/models" {
					t.Error("unexpected route")
				}
				w.Header().Set("Request-Id", "req-0123456")
				w.Header().Set("X-Request-Id", "fixture-key")
				w.Header().Set("Set-Cookie", "private-cookie")
				w.WriteHeader(tc.status)
				fmt.Fprint(w, tc.body)
			}))
			defer server.Close()
			ctx, e := gatewaymodels.Capture(context.Background())
			_, err := gatewaymodels.ListClaude(ctx, server.Client(), server.URL+"/private-tenant", "fixture-key")
			result := launch.ExecuteResult{TargetID: configuration.TargetClaudeDesktop}
			switch {
			case tc.cached:
				result.ModelCatalogStatus = "cached_empty"
			case err == nil:
				err = configuration.ErrClaudeModelsEmpty
			case err == gatewaymodels.ErrInvalid:
				err = configuration.ErrClaudeModelsUnavailable
			}
			recordModelCheck(rec, result, err, e, false)
			if (rec.Latest(result.TargetID).ErrorCode == nil) != tc.cached {
				t.Fatal("wrong failure state")
			}
			files, _ := filepath.Glob(filepath.Join(dir, "errors", "bridge-*.json"))
			if len(files) != 1 {
				t.Fatal("missing report")
			}
			raw, err := os.ReadFile(files[0])
			if err != nil || !json.Valid(raw) {
				t.Fatal("bad report")
			}
			for _, s := range []string{"fixture-key", "private-body", "private-tenant", "private-cookie", "sk-secret", "Bearer"} {
				if strings.Contains(string(raw), s) {
					t.Fatal("sensitive evidence")
				}
			}
			for _, s := range []string{"modelDiscovery", "0123456789abcdef01234567", "req-0123456", "/v1/models", tc.outcome, fmt.Sprintf(`"httpStatus": %d`, tc.status)} {
				if !strings.Contains(string(raw), s) {
					t.Errorf("missing %s", s)
				}
			}
			if tc.cached && !strings.Contains(string(raw), "verified_same_profile") {
				t.Fatal("no cache source")
			}
			if tc.outcome == "empty_data" && (!e.Complete || e.Rows != 0 || !strings.Contains(string(raw), `"dataArrayLength": 0`)) {
				t.Fatal("empty data not evidenced")
			}
			if tc.outcome == "no_compatible_models" && (e.Rows != 3 || e.Compatible == nil || *e.Compatible != 0 || len(e.Sample) != 1) {
				t.Fatal("filtering not evidenced")
			}
		})
	}
}
