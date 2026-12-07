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
	"net/http"
	"net/url"
	"strings"
	"time"
)

const (
	requestTimeout = 5 * time.Second
	maxBodyBytes   = 4 << 20
	maxModelIDLen  = 200
)

var (
	ErrUnavailable = errors.New("gatewaymodels: model list unavailable")
	ErrInvalid     = errors.New("gatewaymodels: invalid model list")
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
	base, err := url.Parse(strings.TrimRight(strings.TrimSpace(baseURL), "/"))
	if err != nil || base.Scheme != "https" || base.Host == "" || strings.TrimSpace(token) == "" || client == nil {
		return nil, ErrUnavailable
	}
	ctx, cancel := context.WithTimeout(ctx, requestTimeout)
	defer cancel()
	base.Path += "/models"
	seen := map[string]bool{}
	cursors := map[string]bool{}
	ids := []string{}
	for page := 0; page < 100; page++ {
		body, err := readPage(ctx, client, base.String(), token)
		if err != nil {
			return nil, err
		}
		validRows := 0
		for _, item := range body.Data {
			id := strings.TrimSpace(item.ID)
			if id == "" || len(id) > maxModelIDLen {
				continue
			}
			validRows++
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
		base.RawQuery = url.Values{"after": {body.LastID}}.Encode()
	}
	return nil, ErrInvalid
}

type modelPage struct {
	Data []struct {
		ID string `json:"id"`
	} `json:"data"`
	HasMore bool   `json:"has_more"`
	LastID  string `json:"last_id"`
}

func readPage(ctx context.Context, client *http.Client, endpoint, token string) (modelPage, error) {
	var page modelPage
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return page, ErrUnavailable
	}
	request.Header.Set("Authorization", "Bearer "+token)
	request.Header.Set("Accept", "application/json")
	response, err := client.Do(request)
	if err != nil {
		return page, ErrUnavailable
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return page, ErrUnavailable
	}
	raw, err := io.ReadAll(io.LimitReader(response.Body, maxBodyBytes+1))
	if err != nil || len(raw) > maxBodyBytes || json.Unmarshal(raw, &page) != nil || page.Data == nil {
		return page, ErrInvalid
	}
	return page, nil
}
