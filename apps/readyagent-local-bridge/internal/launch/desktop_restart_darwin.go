//go:build darwin && cgo

package launch

/*
#cgo LDFLAGS: -framework AppKit
#include <stdlib.h>
int ra_desktop_instance(const char *bundle, double *started, int expected);
*/
import "C"

import (
	"context"
	"syscall"
	"time"
	"unsafe"
)

func runningDesktop(_ context.Context, bundle string, addedAt int64) func(context.Context) error {
	inspect := func(started *C.double, expected C.int) C.int {
		path := C.CString(bundle)
		defer C.free(unsafe.Pointer(path))
		return C.ra_desktop_instance(path, started, expected)
	}
	var started C.double
	pid := inspect(&started, 0)
	if pid <= 0 || (addedAt > 0 && int64(started*1000) >= addedAt) {
		return nil
	}
	return func(ctx context.Context) error {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		switch inspect(&started, pid) {
		case 0:
			return nil // already exited
		case -1:
			return ErrDesktopQuitFailed
		}
		ticker := time.NewTicker(150 * time.Millisecond)
		defer ticker.Stop()
		// Signal 0 only checks existence. Never escalate to forced termination.
		for syscall.Kill(int(pid), 0) != syscall.ESRCH {
			select {
			case <-ctx.Done():
				return ctx.Err()
			case <-ticker.C:
			}
		}
		return nil
	}
}
