package gatewaymodels

import (
	"context"
	"errors"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"
)

// One synchronous discovery per RPC. Keep facts, never a request, response,
// credential, full provider URL, pagination cursor or arbitrary error text.
type Evidence struct {
	Protocol   string        `json:"protocol"`
	Started    time.Time     `json:"startedAt"`
	Duration   int64         `json:"durationMs"`
	Attempts   int           `json:"attempts"`
	Requests   []requestFact `json:"requests"`
	Rows       int           `json:"rowsReceived"`
	Valid      int           `json:"validRows"`
	Sample     []string      `json:"modelIdSample,omitempty"`
	Complete   bool          `json:"complete"`
	Compatible *int          `json:"compatibleModels,omitempty"`
	Outcome    string        `json:"outcome"`
	Cache      string        `json:"cache,omitempty"`
}

type requestFact struct {
	Method    string `json:"method"`
	Endpoint  string `json:"endpoint"`
	Status    int    `json:"httpStatus,omitempty"`
	RequestID string `json:"requestId,omitempty"`
	Rows      *int   `json:"dataArrayLength,omitempty"`
}

type evidenceKey struct{}

func Capture(ctx context.Context) (context.Context, *Evidence) {
	e := new(Evidence)
	return context.WithValue(ctx, evidenceKey{}, e), e
}

func evidence(ctx context.Context) *Evidence {
	e, _ := ctx.Value(evidenceKey{}).(*Evidence)
	return e
}

var safeRequestID = regexp.MustCompile(`^[A-Za-z0-9_-]{6,96}$`)
var safeModel = regexp.MustCompile(`(?i)^(?:[a-z][0-9]{1,3}-)?(?:gpt|claude|gemini|deepseek|text-embedding|qwen|llama|o[134])[-.a-z0-9_]{0,55}$`)
var unsafeValue = regexp.MustCompile(`(?i)sk-|bearer|secret|token|password|api[_-]?key`)
var opaqueValue = regexp.MustCompile(`(?i)[a-z0-9]{25,}`)

func safeEvidenceValue(s, token string) bool {
	return !strings.Contains(strings.ToLower(s), strings.ToLower(strings.TrimSpace(token))) && !unsafeValue.MatchString(s)
}

func (e *Evidence) request(u *url.URL, token string) *requestFact {
	host := u.Host
	if len(host) > 150 || !safeEvidenceValue(host, token) || opaqueValue.MatchString(host) {
		host = "[redacted]"
	}
	path := "/models"
	if strings.HasSuffix(u.Path, "/v1/models") {
		path = "/v1/models"
	}
	if path != u.Path {
		path = "/…" + path
	}
	e.Attempts++
	// Preserve the first attempt and the most recent pages, even for long lists.
	if len(e.Requests) == 4 {
		e.Requests = append(e.Requests[:1], e.Requests[2:]...)
	}
	e.Requests = append(e.Requests, requestFact{Method: http.MethodGet, Endpoint: u.Scheme + "://" + host + path})
	return &e.Requests[len(e.Requests)-1]
}

func (f *requestFact) response(resp *http.Response, token string) {
	f.Status = resp.StatusCode
	for _, name := range []string{"X-Request-ID", "Request-ID", "X-Oneapi-Request-Id", "X-New-Api-Request-Id"} {
		id := resp.Header.Get(name)
		if safeRequestID.MatchString(id) && safeEvidenceValue(id, token) {
			f.RequestID = id
			break
		}
	}
}

func (e *Evidence) finish(ctx context.Context, count int, err error, claude bool) {
	e.Duration = time.Since(e.Started).Milliseconds()
	switch {
	case err == nil:
		e.Complete = true
		e.Outcome = "received"
		if e.Rows == 0 {
			e.Outcome = "empty_data"
		}
		if claude || count == 0 {
			e.compatible(count)
		}
	case errors.Is(err, ErrAccessDenied):
		e.Outcome = "access_denied"
	case errors.Is(err, ErrInsufficientBalance):
		e.Outcome = "insufficient_balance"
	case errors.Is(err, ErrDiscoveryUnsupported):
		e.Outcome = "unsupported"
	case errors.Is(err, ErrInvalid):
		e.Outcome = "invalid_response"
	case errors.Is(ctx.Err(), context.DeadlineExceeded):
		e.Outcome = "timeout"
	default:
		e.Outcome = "unavailable"
	}
}

func (e *Evidence) compatible(n int) {
	e.Compatible = &n
	if n == 0 && e.Rows > 0 {
		e.Outcome = "no_compatible_models"
	}
}

// Codex applies its own compatibility checks after discovery.
func CodexCompatible(ctx context.Context, n int) {
	if e := evidence(ctx); e != nil && e.Complete {
		e.compatible(n)
	}
}
