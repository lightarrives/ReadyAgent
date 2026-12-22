//go:build darwin

package detect

// NewSystemDetector returns the macOS detector.
func NewSystemDetector(homeDir string) (*Detector, error) {
	return NewMacOSDetector(homeDir)
}

// Keep strict verification local to this short-lived detector.
func newSystemBundleProber() BundleProber {
	seal := &bundleSeal{verify: codesignVerifyBundle}
	return BundleProber{Timeout: bundleProbeTimeout, Verify: seal.check}
}
