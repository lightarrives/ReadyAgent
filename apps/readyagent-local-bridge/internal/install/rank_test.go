package install

import (
	"archive/tar"
	"bytes"
	"context"
	crand "crypto/rand"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/operation"
)

// slowHandler trickles bytes so the source looks reachable but slow.
func slowHandler(chunk []byte, every time.Duration) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		flusher, _ := w.(http.Flusher)
		w.WriteHeader(http.StatusOK)
		for {
			if _, err := w.Write(chunk); err != nil {
				return
			}
			if flusher != nil {
				flusher.Flush()
			}
			select {
			case <-r.Context().Done():
				return
			case <-time.After(every):
			}
		}
	}
}

// deadHandler accepts the connection but never answers inside the window.
func deadHandler(w http.ResponseWriter, r *http.Request) {
	<-r.Context().Done()
}

func fastHandler(w http.ResponseWriter, _ *http.Request) {
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(bytes.Repeat([]byte{1}, probeBytes))
}

func rankFixture(t *testing.T, mux *http.ServeMux) (*downloadClient, *httptest.Server) {
	t.Helper()
	server := httptest.NewTLSServer(mux)
	t.Cleanup(server.Close)
	client := newDownloadClient(server.Client().Transport, []string{"127.0.0.1"}, "test")
	client.probeWindow = 1500 * time.Millisecond
	return client, server
}

func TestRankSourcesPrefersClearlyFasterMirrorAndKeepsUnreachableLast(t *testing.T) {
	t.Parallel()
	mux := http.NewServeMux()
	mux.HandleFunc("/slow", slowHandler(bytes.Repeat([]byte{1}, 4<<10), 100*time.Millisecond))
	mux.HandleFunc("/fast", fastHandler)
	mux.HandleFunc("/dead", deadHandler)
	client, server := rankFixture(t, mux)
	sources := []Source{
		{Kind: SourceKindOfficial, URL: server.URL + "/slow"},
		{Kind: SourceKindNPMMirror, URL: server.URL + "/dead"},
		{Kind: SourceKindNPMRegistry, URL: server.URL + "/fast"},
	}
	started := time.Now()
	ranked := client.rankSources(context.Background(), sources)
	if elapsed := time.Since(started); elapsed > 4*time.Second {
		t.Fatalf("ranking took %v, want bounded by the probe window", elapsed)
	}
	got := []string{ranked[0].Kind, ranked[1].Kind, ranked[2].Kind}
	want := []string{SourceKindNPMRegistry, SourceKindOfficial, SourceKindNPMMirror}
	if strings.Join(got, ",") != strings.Join(want, ",") {
		t.Fatalf("ranked = %v, want %v", got, want)
	}
}

func TestShortHTTP200DoesNotOutrankPinnedPackage(t *testing.T) {
	mux := http.NewServeMux()
	mux.HandleFunc("/blocked", func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte("blocked page"))
	})
	mux.HandleFunc("/mirror", func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte("valid"))
	})
	client, server := rankFixture(t, mux)
	sources := []Source{{URL: server.URL + "/blocked", Size: 5}, {URL: server.URL + "/mirror", Size: 5}}
	if got := client.rankSources(context.Background(), sources); got[0] != sources[1] {
		t.Fatalf("first candidate = %s", got[0].URL)
	}
}

func TestDownloadWithoutContentLengthVerifiesActualBytes(t *testing.T) {
	const payload = "pinned bytes"
	mux := http.NewServeMux()
	mux.HandleFunc("/", func(w http.ResponseWriter, _ *http.Request) {
		w.(http.Flusher).Flush()
		_, _ = w.Write([]byte(payload))
	})
	client, server := rankFixture(t, mux)
	for _, test := range []struct {
		expected string
		err      error
	}{
		{payload, nil},
		{payload[1:], errSizeMismatch},
		{payload + "x", errSizeMismatch},
		{strings.ToUpper(payload), errHashMismatch},
	} {
		file, err := os.CreateTemp(t.TempDir(), "package")
		if err != nil {
			t.Fatal(err)
		}
		source := Source{URL: server.URL, Size: int64(len(test.expected)), SHA256: digestOf([]byte(test.expected))}
		err = client.fetch(context.Background(), source, file, nil)
		file.Close()
		if err != test.err {
			t.Errorf("expected %q: got %v, want %v", test.expected, err, test.err)
		}
	}
}

func TestInterruptedDownloadRestartsOnce(t *testing.T) {
	const content = "the complete pinned download"
	for _, recoverable := range []bool{true, false} {
		var calls atomic.Int32
		mux := http.NewServeMux()
		mux.HandleFunc("/", func(w http.ResponseWriter, _ *http.Request) {
			w.Header().Set("Content-Length", strconv.Itoa(len(content)))
			if calls.Add(1) == 1 || !recoverable {
				_, _ = w.Write([]byte("partial"))
				return
			}
			_, _ = w.Write([]byte(content))
		})
		client, server := rankFixture(t, mux)
		file, err := os.CreateTemp(t.TempDir(), "package")
		if err != nil {
			t.Fatal(err)
		}
		source := Source{URL: server.URL, Size: int64(len(content)), SHA256: digestOf([]byte(content))}
		ctx := context.Background()
		err = client.fetch(ctx, source, file, nil)
		if recoverable && err == nil {
			err = verifyFile(ctx, file, source)
		}
		file.Close()
		if calls.Load() != 2 || (recoverable && err != nil) || (!recoverable && err != errDownloadFailed) {
			t.Fatalf("recoverable=%v: %d attempts, error %v", recoverable, calls.Load(), err)
		}
		server.Close()
	}
}

func TestRankSourcesKeepsOfficialFirstWhenComparableAndOrderWhenAllDead(t *testing.T) {
	t.Parallel()
	mux := http.NewServeMux()
	mux.HandleFunc("/fast", fastHandler)
	mux.HandleFunc("/fast2", fastHandler)
	mux.HandleFunc("/dead", deadHandler)
	mux.HandleFunc("/dead2", deadHandler)
	client, server := rankFixture(t, mux)

	comparable := []Source{
		{Kind: SourceKindOfficial, URL: server.URL + "/fast"},
		{Kind: SourceKindNPMMirror, URL: server.URL + "/fast2"},
	}
	ranked := client.rankSources(context.Background(), comparable)
	if ranked[0].Kind != SourceKindOfficial || ranked[1].Kind != SourceKindNPMMirror {
		t.Fatalf("comparable ranked = %v %v, want official first", ranked[0].Kind, ranked[1].Kind)
	}

	dead := []Source{
		{Kind: SourceKindOfficial, URL: server.URL + "/dead"},
		{Kind: SourceKindNPMMirror, URL: server.URL + "/dead2"},
	}
	ranked = client.rankSources(context.Background(), dead)
	if ranked[0].Kind != SourceKindOfficial || ranked[1].Kind != SourceKindNPMMirror {
		t.Fatalf("all-dead ranked = %v %v, want original order", ranked[0].Kind, ranked[1].Kind)
	}

	// A single candidate is never probed.
	only := []Source{{Kind: SourceKindOfficial, URL: server.URL + "/dead"}}
	started := time.Now()
	if ranked = client.rankSources(context.Background(), only); len(ranked) != 1 || time.Since(started) > 500*time.Millisecond {
		t.Fatalf("single source should be returned immediately")
	}

	// Hosts outside the allow-list are unreachable by definition.
	denied := []Source{
		{Kind: SourceKindOfficial, URL: "https://evil.example/x"},
		{Kind: SourceKindNPMMirror, URL: server.URL + "/fast"},
	}
	ranked = client.rankSources(context.Background(), denied)
	if ranked[0].Kind != SourceKindNPMMirror {
		t.Fatalf("denied host ranked first: %v", ranked[0].URL)
	}
}

func TestInstallDownloadsFromFastestSourceWhenOfficialIsSlow(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("macOS only")
	}
	t.Parallel()
	// Pad the mirror tarball with incompressible bytes so the speed probe
	// sees a realistic multi-megabyte asset rather than a few-KB fixture.
	filler := make([]byte, 3<<20)
	if _, err := crand.Read(filler); err != nil {
		t.Fatal(err)
	}
	mirror := tarballWith(t, map[string][]byte{
		"package/package.json": []byte(`{"name":"fake"}`),
		"package/filler.bin":   filler,
		"package/claude":       claudeScript(),
	}, func(writer *tar.Writer) {
		_ = writer.WriteHeader(&tar.Header{Name: "package/", Typeflag: tar.TypeDir, Mode: 0o755})
	})
	var officialFullGets, mirrorFullGets atomic.Int32
	mux := http.NewServeMux()
	// The official source is reachable but trickles; a full download from it
	// would take minutes, so it must never be chosen for the real transfer.
	slow := slowHandler(bytes.Repeat([]byte{1}, 4<<10), 100*time.Millisecond)
	mux.HandleFunc("/official/claude", func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Range") == "" {
			officialFullGets.Add(1)
		}
		slow(w, r)
	})
	mux.HandleFunc("/mirror/claude.tgz", func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Range") == "" {
			mirrorFullGets.Add(1)
		}
		w.Header().Set("Content-Length", itoa(len(mirror)))
		_, _ = w.Write(mirror)
	})
	f := newFixture(t, mux, nil)
	claude := f.assets[TargetClaudeCLI]
	claude.Sources = []Source{
		{Kind: SourceKindOfficial, URL: f.server.URL + "/official/claude", Size: int64(len(claudeScript())), SHA256: digestOf(claudeScript()), Layout: LayoutBareBinary},
		{Kind: SourceKindNPMMirror, URL: f.server.URL + "/mirror/claude.tgz", Size: int64(len(mirror)), SHA256: digestOf(mirror), Layout: LayoutTarballMember, Member: "package/claude"},
	}
	manager, err := NewManager(ManagerConfig{
		HomeDir: f.home, Arch: ArchARM64, Assets: []Asset{f.assets[TargetCodexCLI], claude}, AllowedHosts: []string{"127.0.0.1"},
		Transport: f.server.Client().Transport, Detect: f.detector.Detect, Operations: f.registry,
		ProbeWindow: 1500 * time.Millisecond,
		OSVersion:   func() (string, error) { return "15.3", nil },
		FreeBytes:   func(string) (uint64, error) { return 10 << 30, nil },
		Writable:    func(string) bool { return true },
	})
	if err != nil {
		t.Fatalf("NewManager() error = %v", err)
	}
	f.manager = manager
	final := f.runInstall(t, TargetClaudeCLI, ModeInstall)
	if final.State != operation.StateSucceeded {
		t.Fatalf("final = %+v code=%s", final, describeCode(final.ErrorCode))
	}
	installed, err := os.ReadFile(filepath.Join(f.home, ".local", "share", "claude", "versions", testClaudeVersion))
	if err != nil || !bytes.Equal(installed, claudeScript()) {
		t.Fatalf("installed = %q, %v", installed, err)
	}
	if officialFullGets.Load() != 0 || mirrorFullGets.Load() != 1 {
		t.Fatalf("full GETs official=%d mirror=%d, want 0/1", officialFullGets.Load(), mirrorFullGets.Load())
	}
	f.assertNoScratch(t)
}

// Both responding sources send a partial sample and stall. They share the
// same deadline, so the publisher's 50% throughput advantage must win even
// with a silent third source and the mirror listed first.
func TestMSIXSelectsFastestSourceWithinFiveSeconds(t *testing.T) {
	t.Parallel()
	mux := http.NewServeMux()
	for path, size := range map[string]int{"/mirror": 64 << 10, "/publisher": 96 << 10, "/silent": 0} {
		mux.HandleFunc(path, func(w http.ResponseWriter, r *http.Request) {
			if r.Header.Get("Range") != "bytes=0-2097151" {
				t.Errorf("unexpected probe range: %q", r.Header.Get("Range"))
			}
			if size > 0 {
				w.Header().Set("Content-Range", "bytes 0-2097151/8388608")
				w.WriteHeader(http.StatusPartialContent)
				_, _ = w.Write(make([]byte, size))
				w.(http.Flusher).Flush()
			}
			<-r.Context().Done()
		})
	}
	client, server := rankFixture(t, mux)
	client.probeWindow = 10 * time.Second
	sources := []Source{
		{Kind: SourceKindDesktopMirror, Layout: LayoutMSIX, Size: 8 << 20, URL: server.URL + "/mirror"},
		{Kind: SourceKindCommunityMirror, Layout: LayoutMSIX, Size: 8 << 20, URL: server.URL + "/silent"},
		{Kind: SourceKindOfficial, Layout: LayoutMSIX, Size: 8 << 20, URL: server.URL + "/publisher"},
	}
	started := time.Now()
	got := client.rankSources(context.Background(), sources)
	if elapsed := time.Since(started); elapsed > 5500*time.Millisecond {
		t.Fatalf("desktop probes exceeded shared five-second budget: %v", elapsed)
	}
	if len(got) != 3 || got[0] != sources[2] || got[1] != sources[0] || got[2] != sources[1] {
		t.Fatalf("unexpected desktop download order: %+v", got)
	}
}

func TestToolMirrorSkipsFallbackProbes(t *testing.T) {
	var hits atomic.Int32
	mux := http.NewServeMux()
	mux.HandleFunc("/", func(w http.ResponseWriter, _ *http.Request) {
		hits.Add(1)
		w.WriteHeader(http.StatusOK)
	})
	client, fallback := rankFixture(t, mux)
	sources := []Source{{URL: "https://" + toolMirrorHost + "/package.msix", Layout: LayoutMSIX}, {URL: fallback.URL, Layout: LayoutMSIX}}
	ranked := client.rankSources(context.Background(), sources)
	if hits.Load() != 0 || ranked[0] != sources[0] || ranked[1] != sources[1] {
		t.Fatalf("expected unprobed CDN then fallback, got %+v (%d probes)", ranked, hits.Load())
	}
}
