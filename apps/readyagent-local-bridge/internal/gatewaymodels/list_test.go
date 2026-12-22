package gatewaymodels

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"reflect"
	"testing"
)

func TestListReadsDistinctModelIDsWithBearerKey(t *testing.T) {
	t.Parallel()
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v1/models" || r.Header.Get("Authorization") != "Bearer member-key" {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		_, _ = w.Write([]byte(`{"object":"list","data":[{"id":"gpt-5.6-luna"},{"id":" gpt-5.5 "},{"id":"gpt-5.6-luna"},{"id":""}]}`))
	}))
	defer server.Close()
	ids, err := List(context.Background(), server.Client(), server.URL+"/v1/", "member-key")
	if err != nil || !reflect.DeepEqual(ids, []string{"gpt-5.6-luna", "gpt-5.5"}) {
		t.Fatalf("List() = %v, %v", ids, err)
	}
	if _, err := List(context.Background(), server.Client(), server.URL+"/v1", "wrong"); !errors.Is(err, ErrAccessDenied) {
		t.Fatalf("List() with a rejected key error = %v", err)
	}
	if _, err := List(context.Background(), server.Client(), "http://api.example/v1", "member-key"); !errors.Is(err, ErrUnavailable) {
		t.Fatalf("List() over http error = %v", err)
	}
}

func TestListRejectsAnEmptyOrMalformedList(t *testing.T) {
	t.Parallel()
	for _, body := range []string{`{"data":[]}`, `not json`} {
		server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			_, _ = w.Write([]byte(body))
		}))
		if _, err := List(context.Background(), server.Client(), server.URL+"/v1", "k"); !errors.Is(err, ErrInvalid) {
			t.Fatalf("List(%q) error = %v", body, err)
		}
		server.Close()
	}
}

func TestListAvailableReplacesOnlyWithCompleteResults(t *testing.T) {
	for _, tc := range []struct {
		response string
		want     []string
		invalid  bool
	}{
		{`{"data":[]}`, []string{"claude-first"}, false},
		{`{"data":[{"id":"claude-next"}]}`, []string{"claude-first", "claude-next"}, false},
		{`{"error":"invalid"}`, nil, true},
		{`{"data":[{"id":"oops"}],"has_more":true,"last_id":"c"}`, nil, true},
	} {
		server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.URL.Query().Get("after") == "c" {
				_, _ = w.Write([]byte(tc.response))
				return
			}
			_, _ = w.Write([]byte(`{"data":[{"id":"claude-first"}],"has_more":true,"last_id":"c"}`))
		}))
		ids, err := ListAvailable(context.Background(), server.Client(), server.URL+"/v1", "key")
		server.Close()
		if (err != nil) != tc.invalid || !reflect.DeepEqual(ids, tc.want) {
			t.Fatalf("got %v, %v", ids, err)
		}
	}
}

func TestLoopbackModelDiscovery(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/manual/models" {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		_, _ = w.Write([]byte(`{"data":[{"id":"local-coder"}]}`))
	}))
	defer server.Close()
	ids, err := List(context.Background(), server.Client(), server.URL, "local-key")
	if err != nil || !reflect.DeepEqual(ids, []string{"local-coder"}) {
		t.Fatalf("loopback list: %v, %v", ids, err)
	}
	if _, err := List(context.Background(), server.Client(), server.URL+"/manual", "local-key"); !errors.Is(err, ErrDiscoveryUnsupported) {
		t.Fatalf("unsupported discovery: %v", err)
	}
}

func TestClaudeDiscoveryPreservesAliasesAndUsesCurrentKey(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/gateway/v1/models" || r.Header.Get("x-api-key") != "current" || r.Header.Get("anthropic-version") == "" {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		if r.URL.Query().Get("after_id") == "c" {
			_, _ = w.Write([]byte(`{"data":[{"id":"vendor/claude-sonnet-5"},{"id":"bedrock/us.anthropic.claude-opus-5"}]}`))
			return
		}
		_, _ = w.Write([]byte(`{"data":[{"id":"gpt-only"},{"id":"notclaude-opus"},{"id":"C7-claude-opus5.5"},{"id":"vendor/C7-claude-fable5.2"},{"id":"vendor/claude-sonnet-5"},{"id":"team-coder","anthropic_family_tier":"opus"}],"has_more":true,"last_id":"c"}`))
	}))
	defer server.Close()
	for _, base := range []string{server.URL + "/gateway", server.URL + "/gateway/v1/"} {
		ids, err := ListClaude(context.Background(), server.Client(), base, "current")
		if err != nil || !reflect.DeepEqual(ids, []string{"C7-claude-opus5.5", "vendor/C7-claude-fable5.2", "vendor/claude-sonnet-5", "team-coder", "bedrock/us.anthropic.claude-opus-5"}) {
			t.Fatalf("%v %v", ids, err)
		}
		if _, err := ListClaude(context.Background(), server.Client(), base, "revoked"); !errors.Is(err, ErrAccessDenied) {
			t.Fatalf("rejected key: %v", err)
		}
	}
}

func TestModelListsDistinguishBalanceFromPermissions(t *testing.T) {
	for _, tc := range []struct {
		status int
		body   string
		want   error
	}{
		{402, "", ErrInsufficientBalance},
		{403, `{"error":{"message":"余额不足，Insufficient balance"}}`, ErrInsufficientBalance},
		{403, `{"error":{"code":"insufficient_balance"}}`, ErrInsufficientBalance},
		{400, "credit balance is too low", ErrInsufficientBalance},
		{401, "insufficient balance", ErrAccessDenied},
		{403, "permission denied", ErrAccessDenied},
		{429, "rate limit", ErrUnavailable},
	} {
		server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.WriteHeader(tc.status)
			_, _ = w.Write([]byte(tc.body))
		}))
		for _, list := range []func(context.Context, *http.Client, string, string) ([]string, error){ListAvailable, ListClaude} {
			if _, err := list(context.Background(), server.Client(), server.URL+"/v1", "test"); !errors.Is(err, tc.want) {
				t.Errorf("HTTP %d: got %v, want %v", tc.status, err, tc.want)
			}
		}
		server.Close()
	}
}

func TestBareOriginMatchesEmployeeRouteAndFallsBackOnlyOnMissingPath(t *testing.T) {
	for _, status := range []int{200, 404, 401} {
		var paths []string
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			paths = append(paths, r.Method+" "+r.URL.Path)
			if r.URL.Path == "/v1/models" && status != 200 {
				w.WriteHeader(status)
				return
			}
			_, _ = w.Write([]byte(`{"data":[{"id":"gpt-one"}]}`))
		}))
		_, err := List(context.Background(), server.Client(), server.URL, "test")
		server.Close()
		want := []string{"GET /v1/models"}
		if status == 404 {
			want = append(want, "GET /models")
		}
		if !reflect.DeepEqual(paths, want) || (status == 401) != errors.Is(err, ErrAccessDenied) || (status != 401 && err != nil) {
			t.Fatalf("status %d: %v %v", status, paths, err)
		}
	}
}
