package launch

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"testing"
	"time"
)

func writeFakeBundle(t *testing.T, path string) string {
	t.Helper()
	if err := os.MkdirAll(filepath.Join(path, "Contents", "MacOS"), 0o755); err != nil {
		t.Fatal(err)
	}
	return mustRealPath(t, path)
}

func TestDesktopOfficialLaunchOpensTheBundleWithoutATicket(t *testing.T) {
	t.Parallel()
	home := t.TempDir()
	var bundle, requiredPath string
	if runtime.GOOS == "windows" {
		bundle = filepath.Join(home, "WindowsApps", "Claude_1.46388.4.0_x64__pzs8sxrjxfjjc")
		if err := os.MkdirAll(bundle, 0o755); err != nil {
			t.Fatal(err)
		}
		bundle = mustRealPath(t, bundle)
		requiredPath = filepath.Join(bundle, "AppxManifest.xml")
		const manifest = `<Package><Identity Name="Claude" Version="1.46388.4.0" ProcessorArchitecture="x64"/><Applications><Application Id="Claude"/></Applications></Package>`
		if err := os.WriteFile(requiredPath, []byte(manifest), 0o600); err != nil {
			t.Fatal(err)
		}
	} else {
		bundle = writeFakeBundle(t, filepath.Join(home, "Applications", "Claude.app"))
		requiredPath = filepath.Join(bundle, "Contents", "MacOS")
	}
	var opened []string
	var checkErr, openErr error
	refreshed := false
	terminalOpened := false
	manager := mustManager(t, ManagerConfig{
		HomeDir: home,
		ResolveBookmark: func(context.Context, []byte) (BookmarkResolution, error) {
			return BookmarkResolution{}, errors.New("no bookmark for desktop launches")
		},
		ResolveInstallation: func(_ context.Context, targetID, installationID string) (Installation, error) {
			if installationID != "claude-desktop-install" {
				return Installation{}, ErrInstallationChanged
			}
			return Installation{TargetID: targetID, InstallationID: installationID, Executable: bundle, Version: "1.46388.4"}, nil
		},
		OpenTerminal: func(context.Context, string) error { terminalOpened = true; return nil },
		BeforeOpenClaudeDesktop: func(_ context.Context, installationID string) (string, int64, error) {
			refreshed = installationID == "claude-desktop-install"
			return "", 0, checkErr
		},
		OpenApplication: func(_ context.Context, path string) error {
			if !refreshed {
				t.Fatal("opened Claude before refreshing its catalog")
			}
			opened = append(opened, path)
			return openErr
		},
		Now: func() time.Time { return time.Date(2026, 9, 9, 12, 0, 0, 0, time.UTC) },
	})

	plan, err := manager.Plan(context.Background(), PlanRequest{TargetID: TargetClaudeDesktop, InstallationID: "claude-desktop-install", Mode: ModeOfficial})
	if err != nil || plan.LaunchPlanID == "" || plan.TargetID != TargetClaudeDesktop || plan.ProjectName != "" {
		t.Fatalf("Plan(desktop official) = %+v, %v", plan, err)
	}
	result, err := manager.Execute(context.Background(), plan.LaunchPlanID)
	if err != nil || result.State != "launched" || result.TargetID != TargetClaudeDesktop {
		t.Fatalf("Execute() = %+v, %v", result, err)
	}
	if len(opened) != 1 || opened[0] != bundle || terminalOpened {
		t.Fatalf("opened=%v terminal=%v", opened, terminalOpened)
	}
	if _, err := manager.Execute(context.Background(), plan.LaunchPlanID); !errors.Is(err, ErrPlanNotFound) {
		t.Fatalf("second Execute error = %v", err)
	}

	checkErr = errors.New("model list unavailable")
	blockedPlan, err := manager.Plan(context.Background(), PlanRequest{TargetID: TargetClaudeDesktop, InstallationID: "claude-desktop-install", Mode: ModeOfficial})
	if err != nil {
		t.Fatal(err)
	}
	blocked, err := manager.Execute(context.Background(), blockedPlan.LaunchPlanID)
	if !errors.Is(err, checkErr) || blocked.TargetID != TargetClaudeDesktop || len(opened) != 1 {
		t.Fatalf("blocked launch: %+v, %v; opened %v", blocked, err, opened)
	}
	checkErr = nil

	// An OS activation failure must retain the target for launchErrorCode.
	openErr = os.ErrPermission
	plan, err = manager.Plan(context.Background(), PlanRequest{TargetID: TargetClaudeDesktop, InstallationID: "claude-desktop-install", Mode: ModeOfficial})
	if err != nil {
		t.Fatal(err)
	}
	if got, err := manager.Execute(context.Background(), plan.LaunchPlanID); !errors.Is(err, ErrProcessLaunchFailed) || got.TargetID != TargetClaudeDesktop {
		t.Fatalf("activation failure = %+v, %v", got, err)
	}
	openErr = nil

	// Desktop targets have no managed mode and no project launch.
	if _, err := manager.Plan(context.Background(), PlanRequest{TargetID: TargetClaudeDesktop, InstallationID: "claude-desktop-install", Mode: ModeManaged, ProfileVersion: "2026.09.07.1"}); !errors.Is(err, ErrInvalidInput) {
		t.Fatalf("Plan(desktop managed) error = %v", err)
	}
	if _, err := manager.Plan(context.Background(), PlanRequest{TargetID: TargetClaudeDesktop, InstallationID: "claude-desktop-install", Mode: ModeOfficial, ProjectGrantID: "grant"}); !errors.Is(err, ErrInvalidInput) {
		t.Fatalf("Plan(desktop with project) error = %v", err)
	}

	// The bundle must still be a bundle when the plan runs.
	plan, err = manager.Plan(context.Background(), PlanRequest{TargetID: TargetClaudeDesktop, InstallationID: "claude-desktop-install", Mode: ModeOfficial})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(requiredPath); err != nil {
		t.Fatal(err)
	}
	if got, err := manager.Execute(context.Background(), plan.LaunchPlanID); !errors.Is(err, ErrInstallationChanged) || got.TargetID != TargetClaudeDesktop {
		t.Fatalf("Execute() on a broken bundle = %+v, %v", got, err)
	}
}

func TestDesktopLaunchFailsClosedWithoutAnOpener(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("macOS/POSIX fixture; Windows uses its platform-specific tests")
	}
	t.Parallel()
	home := t.TempDir()
	bundle := writeFakeBundle(t, filepath.Join(home, "Applications", "Codex.app"))
	manager := mustManager(t, ManagerConfig{
		HomeDir: home,
		ResolveBookmark: func(context.Context, []byte) (BookmarkResolution, error) {
			return BookmarkResolution{}, errors.New("unused")
		},
		ResolveInstallation: func(_ context.Context, targetID, installationID string) (Installation, error) {
			return Installation{TargetID: targetID, InstallationID: installationID, Executable: bundle, Version: "26.623.141536"}, nil
		},
		SupportedVersions: map[string]string{TargetCodexCLI: "0.153.4", TargetClaudeCLI: "2.1.263", TargetCodexDesktop: "26.623.141536"},
	})
	plan, err := manager.Plan(context.Background(), PlanRequest{TargetID: TargetCodexDesktop, InstallationID: "codex-desktop-install", Mode: ModeOfficial})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := manager.Execute(context.Background(), plan.LaunchPlanID); !errors.Is(err, ErrProcessLaunchFailed) {
		t.Fatalf("Execute() without opener error = %v", err)
	}
	if _, err := NewManager(ManagerConfig{HomeDir: home, SupportedVersions: map[string]string{TargetCodexCLI: "0.153.4", TargetClaudeCLI: "2.1.263", "codex_web": "1"},
		ResolveBookmark:            func(context.Context, []byte) (BookmarkResolution, error) { return BookmarkResolution{}, nil },
		ResolveInstallation:        func(context.Context, string, string) (Installation, error) { return Installation{}, nil },
		ResolveCurrentInstallation: func(context.Context, string) ([]Installation, error) { return nil, nil },
		ResolveConfiguration:       func(context.Context, string, string) (Configuration, error) { return Configuration{}, nil },
	}); !errors.Is(err, ErrInvalidInput) {
		t.Fatalf("NewManager with an unknown supported target error = %v", err)
	}
}

func TestDesktopRestartRequiresNewModelRunningInstanceAndConsent(t *testing.T) {
	for _, target := range []string{TargetCodexDesktop, TargetClaudeDesktop} {
		t.Run(target, func(t *testing.T) {
			testDesktopRestart(t, target, false)
			t.Run("background", func(t *testing.T) { testDesktopRestart(t, target, true) })
		})
	}
}

func testDesktopRestart(t *testing.T, target string, background bool) {
	home := t.TempDir()
	bundle := writeFakeBundle(t, filepath.Join(home, target+".app"))
	if runtime.GOOS == "windows" {
		bundle = filepath.Join(home, "OpenAI.Codex_26.903.8094.0_x64__2p2nqsd0c76g0")
		if err := os.MkdirAll(bundle, 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(bundle, "AppxManifest.xml"), []byte(`<Package><Identity Name="OpenAI.Codex" Version="26.903.8094.0" ProcessorArchitecture="x64"/><Applications><Application Id="Codex"/></Applications></Package>`), 0600); err != nil {
			t.Fatal(err)
		}
	}
	ctx := context.Background()
	for _, tc := range []struct {
		name, status             string
		running, confirm, refuse bool
		want                     string
	}{
		{"unchanged", "", true, false, false, ""},
		{"metadata", "updated", true, false, false, "updated"},
		{"offline", "cached", true, false, false, "cached"},
		{"cold", "added", false, false, false, "added"},
		{"decline", "added", true, false, false, "deferred"},
		{"accept", "added", true, true, false, "restarted"},
		{"cancel-quit", "added", true, true, true, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			opened, checked, quit := 0, 0, 0
			seeded := false
			m := mustManager(t, ManagerConfig{
				HomeDir: home,
				ResolveBookmark: func(context.Context, []byte) (BookmarkResolution, error) {
					return BookmarkResolution{}, ErrInvalidInput
				},
				ResolveInstallation: func(_ context.Context, target, id string) (Installation, error) {
					return Installation{TargetID: target, InstallationID: id, Executable: bundle, Version: "26.903.8094"}, nil
				},

				OpenApplication: func(context.Context, string) error { opened++; return nil },
			})
			m.afterCodexQuit = func() {
				if quit != 1 || opened != 0 || seeded {
					t.Fatal("locale retry must follow exit and precede launch")
				}
				seeded = true
			}
			check := func(context.Context, string) (string, int64, error) { checked++; return tc.status, 123, nil }
			if target == TargetClaudeDesktop {
				m.beforeOpenClaudeDesktop = check
			} else {
				m.beforeOpenCodexDesktop = check
			}
			m.findDesktop = func(_ context.Context, path string, when int64) func(context.Context) error {
				if tc.status != "added" || path != bundle || when != 123 {
					t.Fatal("unnecessary instance lookup")
				}
				if !tc.running {
					return nil
				}
				return func(context.Context) error {
					quit++
					if !tc.confirm || opened != 0 {
						t.Fatal("quit without consent or after opening")
					}
					if tc.refuse {
						return ErrDesktopQuitFailed
					}
					return nil
				}
			}
			req := PlanRequest{TargetID: target, InstallationID: target + "-install", Mode: ModeOfficial}
			plan, err := m.Plan(ctx, req)
			if err != nil {
				t.Fatal(err)
			}
			if _, err = m.ExecuteLaunch(ctx, plan.LaunchPlanID, true); !errors.Is(err, ErrInvalidInput) {
				t.Fatal("ordinary plan accepted restart")
			}
			plan, err = m.Plan(ctx, req)
			if err != nil {
				t.Fatal(err)
			}
			execute := m.Execute
			if background {
				execute = m.RefreshDesktopModels
			}
			result, err := execute(ctx, plan.LaunchPlanID)
			if err != nil {
				t.Fatal(err)
			}
			if tc.status == "added" && tc.running {
				id := result.ResumePlanID
				if id == "" || result.TargetID != target || result.State != "restart_available" || opened != 0 || quit != 0 {
					t.Fatal("did not wait for confirmation")
				}
				result, err = m.ExecuteLaunch(ctx, id, tc.confirm)
				if _, replay := m.ExecuteLaunch(ctx, id, true); !errors.Is(replay, ErrPlanNotFound) {
					t.Fatal("confirmation reused")
				}
			}
			if seeded != (target == TargetCodexDesktop && tc.confirm && !tc.refuse) {
				t.Fatal("incorrect locale retry")
			}
			if checked != 1 || (quit == 1) != tc.confirm {
				t.Fatalf("checked=%d quit=%d", checked, quit)
			}
			if tc.refuse {
				if !errors.Is(err, ErrDesktopQuitFailed) || opened != 0 {
					t.Fatalf("opened after refusal: %d, %v", opened, err)
				}
			} else if background && !tc.confirm {
				if err != nil || result.TargetID != target || opened != 0 || result.State != "models_checked" || result.ModelCatalogStatus != tc.want {
					t.Fatalf("background opened=%d, result=%+v, err=%v", opened, result, err)
				}
			} else if err != nil || result.TargetID != target || opened != 1 || result.State != "launched" || result.ModelCatalogStatus != tc.want {
				t.Fatalf("opened=%d, result=%+v, err=%v", opened, result, err)
			}
		})
	}
}

func TestLocalizedClaudeResolvesAfterPreflightAndFailsClosed(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("macOS application opener fixture")
	}
	home := t.TempDir()
	original := writeFakeBundle(t, filepath.Join(home, "Applications", "Claude.app"))
	private := writeFakeBundle(t, filepath.Join(home, "components", "ReadyAgent Claude.app"))
	preflight := false
	var selected, opened string
	var check error
	manager := mustManager(t, ManagerConfig{
		HomeDir: home,
		ResolveBookmark: func(context.Context, []byte) (BookmarkResolution, error) {
			return BookmarkResolution{}, ErrInvalidInput
		},
		ResolveInstallation: func(ctx context.Context, target, id string) (Installation, error) {
			return Installation{TargetID: target, InstallationID: id, Executable: original, Version: "1.46388.4"}, nil
		},
		BeforeOpenClaudeDesktop: func(context.Context, string) (string, int64, error) { preflight = true; return "", 0, nil },
		ResolveClaudeApplication: func(_ context.Context, version string) (string, error) {
			if !preflight || version != "1.46388.4" {
				t.Fatal("missing preflight")
			}
			return selected, check
		},
		OpenApplication: func(_ context.Context, path string) error { opened = path; return nil },
	})
	for _, want := range []string{private, original, ""} {
		preflight = false
		opened = ""
		selected = private
		if want == original {
			selected = ""
		}
		if want == "" {
			check = errors.New("signature failed")
		}
		plan, err := manager.Plan(context.Background(), PlanRequest{TargetID: TargetClaudeDesktop, InstallationID: "claude-desktop-install", Mode: ModeOfficial})
		if err != nil {
			t.Fatal(err)
		}
		_, err = manager.Execute(context.Background(), plan.LaunchPlanID)
		if (err != nil) != (check != nil) || opened != want {
			t.Fatal(want, opened, err)
		}
	}
}
