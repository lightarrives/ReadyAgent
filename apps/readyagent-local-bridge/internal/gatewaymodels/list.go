// Package gatewaymodels reads the model ids a gateway key may use, from the
// relay's OpenAI-style GET {base_url}/models (contract §2.7.2 "模型选择"). The
// relay's group configuration is the only source of the list: ReadyAgent keeps no
// model list of its own.
package gatewaymodels

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"
	"unicode"
)

const (
	requestTimeout = 5 * time.Second
	maxBodyBytes   = 4 << 20
	maxModelIDLen  = 200
)

var (
	ErrInsufficientBalance  = errors.New("gatewaymodels: insufficient balance")
	ErrUnavailable          = errors.New("gatewaymodels: model list unavailable")
	ErrDiscoveryUnsupported = errors.New("gatewaymodels: model discovery unsupported")
	ErrAccessDenied         = errors.New("gatewaymodels: key denied")
	ErrInvalid              = errors.New("gatewaymodels: invalid model list")
)

// List returns the distinct model ids of GET {baseURL}/models, in response order.
func List(ctx context.Context, client *http.Client, baseURL, token string) ([]string, error) {
	ids, err := ListAvailable(ctx, client, baseURL, token)
	if err == nil && len(ids) == 0 {
		return nil, ErrInvalid
	}
	return ids, err
}

// ListAvailable accepts an explicitly empty data array. Only a complete response
// can replace the desktop's last successful model list.
func ListAvailable(ctx context.Context, client *http.Client, baseURL, token string) ([]string, error) {
	return listAvailable(ctx, client, baseURL, token, false)
}

// ListClaude lists the models this key can offer in Claude Desktop. Preserve
// gateway routing IDs, including opaque aliases with an explicit Claude tier.
func ListClaude(ctx context.Context, client *http.Client, baseURL, token string) ([]string, error) {
	return listAvailable(ctx, client, baseURL, token, true)
}

// Keep routing prefixes such as C7- and vendor namespaces in the wire ID.
// Match only a delimited family in the final segment, as in isClaudeModelId.
var claudeID = regexp.MustCompile(`(?:^|[-_.:])claude-[^/\s]+$`)

func ClaudeModelID(id string) bool {
	leaf := strings.ToLower(id[strings.LastIndex(id, "/")+1:])
	return claudeID.MatchString(leaf) || claudeTier(leaf)
}

func claudeTier(tier string) bool {
	switch strings.ToLower(tier) {
	case "sonnet", "opus", "haiku", "fable":
		return true
	}
	return false
}

func listAvailable(ctx context.Context, client *http.Client, baseURL, token string, claude bool) (result []string, failure error) {
	trace := evidence(ctx)
	if trace != nil {
		trace.Started = time.Now().UTC()
		trace.Protocol = "openai"
		if claude {
			trace.Protocol = "anthropic"
		}
		defer func() { trace.finish(ctx, len(result), failure, claude) }()
	}
	base, err := url.Parse(strings.TrimRight(strings.TrimSpace(baseURL), "/"))
	if err != nil || base.Host == "" || base.User != nil || base.RawQuery != "" || base.ForceQuery || base.Fragment != "" || strings.TrimSpace(token) == "" || client == nil {
		return nil, ErrUnavailable
	}
	local := base.Hostname() == "localhost" || net.ParseIP(base.Hostname()).IsLoopback()
	if base.Scheme != "https" && !(local && base.Scheme == "http") {
		return nil, ErrUnavailable
	}
	ctx, cancel := context.WithTimeout(ctx, requestTimeout)
	defer cancel()
	// Match ProviderModelFetcher for a bare origin. Some legacy relays
	// implement only /models, so retry that route only on a missing endpoint.
	bare := !claude && base.Path == ""
	if bare || claude && !strings.HasSuffix(base.Path, "/v1") {
		base.Path += "/v1"
	}
	base.Path += "/models"
	seen := map[string]bool{}
	cursors := map[string]bool{}
	ids := []string{}
	for page := 0; page < 100; page++ {
		body, err := readPage(ctx, client, base.String(), token, claude)
		if bare && page == 0 && errors.Is(err, ErrDiscoveryUnsupported) {
			base.Path = "/models"
			body, err = readPage(ctx, client, base.String(), token, false)
		}
		if err != nil {
			return nil, err
		}
		validRows := 0
		for _, item := range body.Data {
			id := strings.TrimSpace(item.ID)
			if id == "" || len(id) > maxModelIDLen || strings.ContainsFunc(id, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsControl(r) }) {
				continue
			}
			validRows++
			if trace != nil {
				trace.Valid++
				if len(trace.Sample) < 6 && safeModel.MatchString(id) && !opaqueValue.MatchString(id) && safeEvidenceValue(id, token) {
					trace.Sample = append(trace.Sample, id)
				}
			}
			if claude && !ClaudeModelID(id) && !claudeTier(item.Tier) {
				continue
			}
			if !seen[id] {
				ids = append(ids, id)
				seen[id] = true
			}
		}
		if len(body.Data) > 0 && validRows == 0 {
			return nil, ErrInvalid
		}
		if !body.HasMore {
			return ids, nil
		}
		if body.LastID == "" || cursors[body.LastID] {
			return nil, ErrInvalid
		}
		cursors[body.LastID] = true
		cursorKey := "after"
		if claude {
			cursorKey = "after_id"
		}
		base.RawQuery = url.Values{cursorKey: {body.LastID}}.Encode()
	}
	return nil, ErrInvalid
}

type modelPage struct {
	Data []struct {
		ID   string `json:"id"`
		Tier string `json:"anthropic_family_tier"`
	} `json:"data"`
	HasMore bool   `json:"has_more"`
	LastID  string `json:"last_id"`
}

// InsufficientBalance requires an explicit payment signal. A plain 403
// (permissions), a 401 or a rate limit must never unlock a cached model list.
func InsufficientBalance(status int, message string) bool {
	if status == http.StatusUnauthorized {
		return false
	}
	if status == http.StatusPaymentRequired {
		return true
	}
	s := strings.ToLower(message)
	for _, text := range []string{"余额不足", "账户欠费", "额度不足", "insufficient balance", "insufficient_balance", "insufficient funds", "insufficient credits", "credit balance is too low", "not enough credits"} {
		if strings.Contains(s, text) {
			return true
		}
	}
	return false
}

// Read only a bounded error body. Never log the gateway payload.
func PaymentResponse(response *http.Response) bool {
	switch response.StatusCode {
	case http.StatusPaymentRequired:
		return true
	case http.StatusBadRequest, http.StatusForbidden, http.StatusTooManyRequests:
		body, _ := io.ReadAll(io.LimitReader(response.Body, 8192))
		var payload any
		if json.Unmarshal(body, &payload) == nil {
			body, _ = json.Marshal(payload)
		}
		return InsufficientBalance(response.StatusCode, string(body))
	}
	return false
}

func readPage(ctx context.Context, client *http.Client, endpoint, token string, claude bool) (modelPage, error) {
	var page modelPage
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return page, ErrUnavailable
	}
	request.Header.Set("Authorization", "Bearer "+token)
	if claude {
		request.Header.Set("anthropic-version", "2023-06-01")
		request.Header.Set("x-api-key", token)
	}
	request.Header.Set("Accept", "application/json")
	trace := evidence(ctx)
	var fact *requestFact
	if trace != nil {
		fact = trace.request(request.URL, token)
	}
	response, err := client.Do(request)
	if err != nil {
		return page, ErrUnavailable
	}
	defer response.Body.Close()
	if fact != nil {
		fact.response(response, token)
	}
	if PaymentResponse(response) {
		return page, ErrInsufficientBalance
	}
	if response.StatusCode == http.StatusUnauthorized || response.StatusCode == http.StatusForbidden {
		return page, ErrAccessDenied
	}
	if response.StatusCode == http.StatusNotFound || response.StatusCode == http.StatusMethodNotAllowed {
		return page, ErrDiscoveryUnsupported
	}
	if response.StatusCode != http.StatusOK {
		return page, ErrUnavailable
	}
	raw, err := io.ReadAll(io.LimitReader(response.Body, maxBodyBytes+1))
	if err != nil || len(raw) > maxBodyBytes || json.Unmarshal(raw, &page) != nil || page.Data == nil {
		return page, ErrInvalid
	}
	if fact != nil {
		count := len(page.Data)
		fact.Rows = &count
		trace.Rows += count
	}
	return page, nil
}
