package credential

import (
	"context"
	"errors"
	"os"
	"path/filepath"
)

// The stock desktop helper has no arguments other than its target. Keep its
// original credential intact when the localized app and CLI switch together.
// Before the first switch, the existing selection is read without copying it.
type localizedStore struct {
	stock, managed secureItemBackend
}

const claudeAccount = "community-byok-" + TargetClaudeCLI + "-v1"

func (s localizedStore) Load(ctx context.Context, name string) ([]byte, error) {
	if name != claudeAccount {
		return s.stock.Load(ctx, name)
	}
	raw, err := s.managed.Load(ctx, name)
	if errors.Is(err, ErrNotFound) {
		return s.stock.Load(ctx, name)
	}
	if err == nil && len(raw) == 0 {
		return nil, ErrNotFound
	}
	return raw, err
}
func (s localizedStore) Save(ctx context.Context, name string, raw []byte) error {
	if name != claudeAccount {
		return s.stock.Save(ctx, name, raw)
	}
	return s.managed.Save(ctx, name, raw)
}
func (s localizedStore) Delete(ctx context.Context, name string) error {
	if name != claudeAccount {
		return s.stock.Delete(ctx, name)
	}
	// A tombstone prevents an explicit removal from reviving the stock key.
	return s.managed.Save(ctx, name, nil)
}

func NewLocalizedCommunityManager() (*CommunityManager, error) {
	root, err := os.UserConfigDir()
	if err != nil {
		return nil, err
	}
	base := filepath.Join(root, "com.lightarrives.readyagent", "community-credentials")
	return &CommunityManager{backend: localizedStore{stock: &communityFileBackend{root: filepath.Join(base, "tools")}, managed: &communityFileBackend{root: filepath.Join(base, "claude-zh")}}}, nil
}
