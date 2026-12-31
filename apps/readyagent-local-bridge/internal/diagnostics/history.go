package diagnostics

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"time"
)

// Record only fixed protocol names and typed facts. In particular, command
// output, request arguments, error strings and absolute user paths never enter
// this archive. It is local-only, separate from diagnostics.get_latest.
const historyLimit = 16

var historyMu sync.Mutex
var historyName = regexp.MustCompile(`^bridge-[0-9]+-[0-9]+\.json$`)
var versionPattern = regexp.MustCompile(`^v?[0-9]+(?:\.[0-9]+){1,4}(?:[+-][0-9]+)?$`)
var tracePattern = regexp.MustCompile(`^[0-9a-f]{24}$`)
var labelPattern = regexp.MustCompile(`^[a-zA-Z0-9_.-]{1,80}$`)
var safeSegment = regexp.MustCompile(`(?i)^(applications|chatgpt\.app|codex(\.app|\.exe|\.cmd|-cli)?|codexcli\.app|claude(\.app|\.exe|\.cmd|-code)?|contents|resources|macos|bin|\.local|\.codex|\.claude|share|versions|packages|standalone|appdata|local|roaming|program files|windowsapps|openai|app|usr|opt|homebrew|npm|node_modules|@openai|@anthropic-ai|config\.toml|settings\.json|library|application support|claude_desktop_config\.json)$`)

type sessionTrace struct {
	App           string
	Steps         []string
	Installations map[string]fileFact
	Destinations  map[string]fileFact `json:"Destinations,omitempty"`
	ProbeFailure  *probeFailure
}
type fileFact struct{ Path, Mode, ParentMode, Source, Version string }
type probeFailure struct {
	Stage, Reason string
	Executable    fileFact
	Stack         []string
}

func label(v string) string {
	if labelPattern.MatchString(v) {
		return v
	}
	return ""
}
func bridgeVersionLabel(v string) string {
	if strings.Contains(v, "+") {
		return version(v)
	}
	return label(v)
}
func version(v string) string {
	if versionPattern.MatchString(v) {
		return v
	}
	return ""
}
func (r *Recorder) Trace(step, app string) {
	if r.path == "" || label(step) == "" {
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if app != "" {
		r.trace.App = version(app)
	}
	steps := r.trace.Steps
	if len(steps) > 0 && strings.HasSuffix(steps[len(steps)-1], " "+step) {
		return
	}
	if len(steps) >= 64 {
		steps = steps[1:]
	}
	r.trace.Steps = append(steps, r.now().UTC().Format("15:04:05.000")+" "+step)
}
func fileMode(path string) string {
	info, err := os.Lstat(path)
	switch {
	case err == nil:
		return info.Mode().String()
	case os.IsPermission(err):
		return "permission_denied"
	case os.IsNotExist(err):
		return "missing"
	default:
		return "unknown"
	}
}
func fact(path string) fileFact {
	if !filepath.IsAbs(path) {
		return fileFact{}
	}
	rendered := filepath.ToSlash(path)
	if home, err := os.UserHomeDir(); err == nil && strings.HasPrefix(rendered, filepath.ToSlash(home)+"/") {
		rendered = "~" + strings.TrimPrefix(rendered, filepath.ToSlash(home))
	}
	parts := strings.Split(rendered, "/")
	if len(parts) > 18 {
		parts = append([]string{"…"}, parts[len(parts)-17:]...)
	}
	for i, s := range parts {
		if s != "" && s != "~" && !safeSegment.MatchString(s) && version(s) == "" {
			parts[i] = "…"
		}
	}
	return fileFact{Path: strings.Join(parts, "/"), Mode: fileMode(path), ParentMode: fileMode(filepath.Dir(path))}
}
func (r *Recorder) Installation(target, source, path, v string) {
	if r.path == "" {
		return
	}
	f := fact(path)
	f.Source = label(source)
	f.Version = version(v)
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.trace.Installations == nil {
		r.trace.Installations = map[string]fileFact{}
	}
	r.trace.Installations[label(target)] = f
}

// Destination is the intended path even when no executable was installed.
// Never serialize a raw path or interpret Windows file mode as an ACL.
func (r *Recorder) Destination(target, path, v string) {
	if r.path == "" {
		return
	}
	f := fact(path)
	f.Version = version(v)
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.trace.Destinations == nil {
		r.trace.Destinations = map[string]fileFact{}
	}
	r.trace.Destinations[label(target)] = f
}

// Capture the probe stack before it unwinds. Never print raw stack arguments.
func stack() []string {
	pcs := make([]uintptr, 48)
	n := runtime.Callers(2, pcs)
	frames := runtime.CallersFrames(pcs[:n])
	var out []string
	for {
		f, more := frames.Next()
		out = append(out, fmt.Sprintf("%s %s:%d", filepath.Base(f.Function), filepath.Base(f.File), f.Line))
		if !more {
			break
		}
	}
	return out
}
func (r *Recorder) Probe(stage, path string, err error) {
	if r.path == "" {
		return
	}
	reason := "command_failed"
	var exit *exec.ExitError
	switch {
	case errors.Is(err, context.DeadlineExceeded):
		reason = "timeout"
	case errors.Is(err, context.Canceled):
		reason = "cancelled"
	case errors.Is(err, os.ErrPermission):
		reason = "permission_denied"
	case errors.Is(err, os.ErrNotExist):
		reason = "missing"
	case errors.As(err, &exit):
		reason = fmt.Sprintf("exit_%d", exit.ExitCode())
	}
	p := &probeFailure{label(stage), reason, fact(path), stack()}
	r.mu.Lock()
	defer r.mu.Unlock()
	r.trace.ProbeFailure = p
}

func (r *Recorder) archiveLocked(target string, item record) {
	id := os.Getenv("READYAGENT_TRACE_ID")
	if !tracePattern.MatchString(id) {
		id = ""
	}
	_, suffix, _ := strings.Cut(item.errorCode, "-")
	_, reason, _ := strings.Cut(suffix, "-")
	event := map[string]any{
		"time": item.occurredAt.Format(time.RFC3339Nano), "operationId": id,
		"bridge": bridgeVersionLabel(r.bridgeVersion), "os": runtime.GOOS, "arch": runtime.GOARCH,
		"target": label(target), "kind": label(item.kind), "stage": label(item.stage), "code": item.errorCode,
		"reason": localFailureDetails[reason], "session": r.trace, "stack": stack(),
	}
	if item.discovery != nil {
		event["modelDiscovery"] = item.discovery
	}
	if r.ConfigPath != nil {
		event["config"] = fact(r.ConfigPath(target))
	}
	data, err := json.MarshalIndent(event, "", "  ")
	if err != nil || len(data) > 64<<10 {
		return
	}
	historyMu.Lock()
	defer historyMu.Unlock()
	dir := filepath.Join(filepath.Dir(r.path), "errors")
	if err := os.MkdirAll(dir, 0700); err != nil {
		return
	}
	if info, err := os.Lstat(dir); err != nil || !info.IsDir() {
		return
	}
	f, err := os.CreateTemp(dir, fmt.Sprintf("bridge-%019d-*.json", item.occurredAt.UnixNano()))
	if err != nil {
		return
	}
	_, err = f.Write(data)
	if closeErr := f.Close(); err != nil || closeErr != nil {
		_ = os.Remove(f.Name())
		return
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	count := 0
	for i := len(entries) - 1; i >= 0; i-- {
		e := entries[i]
		if !e.Type().IsRegular() || !historyName.MatchString(e.Name()) {
			continue
		}
		count++
		if count > historyLimit {
			_ = os.Remove(filepath.Join(dir, e.Name()))
		}
	}
}
