//go:build !windows && (!darwin || !cgo)

package launch

import "context"

func runningDesktop(context.Context, string, int64) func(context.Context) error { return nil }
