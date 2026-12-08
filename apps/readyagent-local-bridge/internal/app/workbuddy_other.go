//go:build !windows

package app

import (
	"context"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/launch"
)

func openWorkBuddy(ctx context.Context, path string) error {
	return launch.NewMacOSApplicationOpener()(ctx, path)
}
