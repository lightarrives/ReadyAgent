//go:build !darwin

package detect

func newSystemBundleProber() BundleProber {
	return BundleProber{Timeout: bundleProbeTimeout}
}
