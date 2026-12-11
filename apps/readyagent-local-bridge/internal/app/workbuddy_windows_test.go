//go:build windows

package app

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/configuration"
	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/detect"
)

func TestWorkBuddyOpenVerifiesOnceBeforeLaunching(t *testing.T) {
	// where.exe with no arguments exits immediately. No installed desktop or
	// external connection is required for this bridge regression test.
	path := filepath.Join(os.Getenv("SystemRoot"), "System32", "where.exe")
	for _, tc := range []struct {
		name string
		err  error
	}{
		{"trusted", nil},
		{"invalid signature", detect.ErrProbeFailed},
		{"signature check timed out", detect.ErrProbeTimeout},
	} {
		t.Run(tc.name, func(t *testing.T) {
			probes := 0
			d, err := detect.NewDetector(func(context.Context, string) ([]detect.Candidate, error) {
				return []detect.Candidate{{RealPath: path, Source: detect.SourceOfficial}}, nil
			}, func(context.Context, string, detect.Candidate) (string, error) {
				probes++
				return "5.11.3", tc.err
			}, make([]byte, 32))
			if err != nil {
				t.Fatal(err)
			}
			_, err = WorkBuddyHandler(d, nil, nil)(context.Background(), configuration.WorkBuddyRequest{Action: "open"})
			if (err != nil) != (tc.err != nil) || probes != 1 {
				t.Fatalf("open error = %v, probes = %d", err, probes)
			}
		})
	}
}
