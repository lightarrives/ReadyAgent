// Package install implements one-click installation of the locked Codex CLI
// and Claude Code CLI versions from their publishers' official release
// channels. Every URL, size and SHA-256 is fixed at build time; the App and the
// server never supply them.
//
// Each mirrored tool prefers its pinned ReadyAgent CDN copy. Fallbacks include the publisher's
// direct download, the publisher's own npm package on the official registry,
// and the same npm tarball on the npmmirror.com registry (a byte-identical
// mirror of the official registry that is reachable from networks where the
// first two are not). Integrity never depends on the transport: every source
// carries its own locked size and SHA-256, and the extracted executable is
// additionally checked against the locked binary hash when one is known.
package install

import (
	"errors"
	"net/url"
	"path"
	"regexp"
	"slices"
	"strings"
)

const (
	TargetCodexCLI         = "codex_cli"
	TargetClaudeCLI        = "claude_cli"
	TargetCodexDesktop     = "codex_desktop"
	TargetClaudeDesktop    = "claude_desktop"
	TargetWorkBuddyDesktop = "workbuddy_desktop"
	LockedWorkBuddyVersion = "5.11.3"

	ArchARM64 = "arm64"
	ArchX64   = "x64"

	// Platforms an asset installs on (the catalog's platform names).
	PlatformMacOS   = "macos"
	PlatformWindows = "windows"

	// LayoutTarballSingle expects a gzip tarball whose only regular file is the
	// executable; LayoutBareBinary expects the executable itself;
	// LayoutTarballMember extracts exactly the named member of a gzip tarball;
	// LayoutAppBundleZip expects a zip whose only top-level entry is the
	// application bundle named by the asset (desktop targets, M3).
	LayoutTarballSingle = "tarball_single"
	LayoutBareBinary    = "bare_binary"
	LayoutTarballMember = "tarball_member"
	LayoutAppBundleZip  = "app_bundle_zip"
	// LayoutTarballTree extracts every regular file below the named member
	// directory of a gzip tarball, keeping relative paths and executable bits:
	// the Codex CLI package (@openai/codex platform tarball, layoutVersion 1)
	// is bin/codex plus bin/codex-code-mode-host, codex-path/rg and
	// codex-resources/, and Codex refuses Code Mode when the host binary is
	// not beside it (2026-09-10 test machines). Codex CLI only.
	LayoutTarballTree = "tarball_tree"
	// LayoutHostBundleTarZst is the Claude Code host bundle (claude.app.tar.zst)
	// Claude Desktop pins; it is never a build-time asset (M3 Task 8).
	LayoutHostBundleTarZst = "host_bundle_tar_zst"
	// LayoutAppBundleDMG expects a disk image whose volume root holds the
	// application bundle named by the asset (the community mirror of Claude
	// Desktop publishes DMGs, M3 Task 9).
	LayoutAppBundleDMG = "app_bundle_dmg"
	// LayoutMSIX is a Windows app package (desktop targets on Windows, M3-W):
	// its Authenticode signature and AppxManifest identity are checked, then
	// the OS registers it (Add-AppxPackage) — the Bridge never unpacks it.
	LayoutMSIX          = "msix"
	LayoutUserInstaller = "windows_user_installer"
	// LayoutHostBinaryZst is the zstd stream of the bare Claude Code host
	// executable Claude Desktop downloads on Windows (claude.exe.zst); like
	// the other host layouts it is never a build-time asset.
	LayoutHostBinaryZst = "host_binary_zst"
	// LayoutHostBinaryNPMTgz is the bare Claude Code executable inside an
	// @anthropic-ai/claude-code-darwin-<arch> npm tarball; like the host bundle
	// it is never a build-time asset (M3 Task 9).
	LayoutHostBinaryNPMTgz = "host_binary_npm_tgz"

	SourceOfficialTencent   = "official_tencent"
	SourceOfficialOpenAI    = "official_openai"
	SourceOfficialAnthropic = "official_anthropic"

	// Source kinds in fallback order.
	SourceKindOfficial    = "official"
	SourceKindNPMRegistry = "npm_registry"
	SourceKindNPMMirror   = "npm_mirror"
	// SourceKindCommunityMirror is a third-party re-host of the publisher's
	// own installer (github.com/Wangnov/claude-app-mirror). Integrity never
	// rests on it: the fixed size, SHA-256 and the publisher's Developer ID
	// signature are checked exactly as for the official source.
	SourceKindCommunityMirror = "community_mirror"
	SourceKindDesktopMirror   = "desktop_mirror"
	// SourceKindReadyAgentPackage is a package the platform hosts (object storage
	// behind a Bus redirect, a CDN, or an external https address an operator
	// entered) and lists in the signed version catalog. It is never a
	// build-time source: such assets exist only after catalog.apply verified
	// the catalog, and only their downloads may use the catalog's extra hosts.
	SourceKindReadyAgentPackage = "readyagent_package"

	MinOSVersion = "11.0"

	// Locked release versions (see M1G plan §2 and M3 plan §2).
	LockedCodexVersion         = "0.177.3"
	LockedClaudeVersion        = "2.1.346"
	LockedCodexDesktopVersion  = "26.1209.32027"
	LockedClaudeDesktopVersion = "19.9903.1"
	// Windows desktop packages (M3-W, spike 2026-09-10). MSIX versions are
	// four-part (19.9903.1.0); the Bridge compares the first three, which is
	// what the publishers call the release.
	LockedCodexDesktopVersionWindows  = "26.1209.2770"
	LockedClaudeDesktopVersionWindows = LockedClaudeDesktopVersion
)

// LockedVersions returns the locked version of every target on a platform;
// the CLIs are the same everywhere, the desktop applications differ.
func LockedVersions(platform string) map[string]string {
	versions := map[string]string{
		TargetCodexCLI:      LockedCodexVersion,
		TargetClaudeCLI:     LockedClaudeVersion,
		TargetCodexDesktop:  LockedCodexDesktopVersion,
		TargetClaudeDesktop: LockedClaudeDesktopVersion,
	}
	if platform == PlatformWindows {
		versions[TargetCodexDesktop] = LockedCodexDesktopVersionWindows
		versions[TargetClaudeDesktop] = LockedClaudeDesktopVersionWindows
	}
	return versions
}

var (
	ErrInvalidManifest = errors.New("install: invalid manifest")

	sha256Pattern     = regexp.MustCompile(`^[0-9a-f]{64}$`)
	sha512Pattern     = regexp.MustCompile(`^[0-9a-f]{128}$`)
	versionPattern    = regexp.MustCompile(`^[0-9]+\.[0-9]+\.[0-9]+$`)
	bundleNamePattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9 ._-]*\.app$`)
	bundleIDPattern   = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9.-]*$`)
	teamIDPattern     = regexp.MustCompile(`^[A-Z0-9]{10}$`)
	// publisherIDPattern is the 13-character Crockford base32 hash Windows
	// derives from a package's signing certificate.
	publisherIDPattern = regexp.MustCompile(`^[a-z0-9]{13}$`)
)

// Source is one build-time locked download location for an asset.
type Source struct {
	Kind   string
	URL    string
	Size   int64
	SHA256 string
	// SHA512 is only used by a host component tarball derived from the npm
	// registry's signed package document (host_npm_derived.go), which
	// publishes sha512 integrity but no sha256.
	SHA512 string
	Layout string
	Member string
}

// Host returns the source host for display.
func (s Source) Host() string {
	parsed, err := url.Parse(s.URL)
	if err != nil {
		return ""
	}
	return parsed.Hostname()
}

// Validate checks the source is internally consistent.
func (s Source) Validate() error {
	digestOK := sha256Pattern.MatchString(s.SHA256)
	if s.SHA512 != "" {
		// Only a registry-signed host tarball may rely on sha512 alone.
		if !sha512Pattern.MatchString(s.SHA512) {
			return ErrInvalidManifest
		}
		if s.SHA256 == "" && s.Kind == SourceKindNPMMirror && s.Layout == LayoutHostBinaryNPMTgz {
			digestOK = true
		}
	}
	if (s.Kind != SourceKindOfficial && s.Kind != SourceKindNPMRegistry && s.Kind != SourceKindNPMMirror &&
		s.Kind != SourceKindCommunityMirror && s.Kind != SourceKindDesktopMirror && s.Kind != SourceKindReadyAgentPackage) ||
		s.Size <= 0 || !digestOK {
		return ErrInvalidManifest
	}
	switch s.Layout {
	case LayoutTarballSingle, LayoutBareBinary, LayoutAppBundleZip, LayoutAppBundleDMG, LayoutMSIX, LayoutUserInstaller,
		LayoutHostBundleTarZst, LayoutHostBinaryNPMTgz, LayoutHostBinaryZst:
		if s.Member != "" {
			return ErrInvalidManifest
		}
	case LayoutTarballMember, LayoutTarballTree:
		if s.Member == "" || !safeArchiveName(s.Member) || path.Clean(s.Member) != s.Member {
			return ErrInvalidManifest
		}
	default:
		return ErrInvalidManifest
	}
	parsed, err := url.Parse(s.URL)
	if err != nil || parsed.Scheme != "https" || parsed.Hostname() == "" || parsed.User != nil ||
		parsed.Fragment != "" || strings.TrimSpace(s.URL) != s.URL {
		return ErrInvalidManifest
	}
	return nil
}

// Asset is one build-time locked executable for a target and architecture.
type Asset struct {
	TargetID string
	// Platform is PlatformMacOS or PlatformWindows; the compiled-in macOS
	// assets predate the field and leave it empty (see PlatformName).
	Platform string
	Arch     string
	Version  string
	MinOS    string // Minimum declared by this specific pinned package, if known.
	Source   string
	// BinarySHA256 is the locked hash of the installed executable itself. When
	// set, every source must yield exactly these bytes.
	BinarySHA256 string
	Sources      []Source
	// Desktop targets only: the bundle name inside an Applications folder and
	// the identifier and publisher Developer ID Team its signature must carry.
	BundleName       string
	BundleIdentifier string
	TeamIdentifier   string
	// BundleAliases are other names the publisher ships the same bundle
	// (identifier and Team unchanged) under: Codex Desktop's official archives
	// became ChatGPT-darwin-*.zip holding ChatGPT.app. A zip may carry any of
	// BundleName and the aliases; repair, upgrade and rollback replace an
	// existing bundle under every one of them (contract §2.7.3).
	BundleAliases []string
	// Windows desktop targets only (M3-W): the MSIX identity the package must
	// declare (AppxManifest Identity Name, and the publisher id the OS derives
	// from the signing certificate — the PackageFamilyName is Name_PublisherID),
	// the Authenticode signer subject CN the package must carry, and whether
	// registering it needs an administrator (Claude Desktop declares a
	// packaged service, so a per-user Add-AppxPackage is refused).
	PackageName        string
	PackagePublisherID string
	SignerName         string
	RequiresElevation  bool
	// FromCatalog marks an asset built from the signed version catalog rather
	// than the compiled-in manifest.
	FromCatalog bool
}

// PackageFamilyName is the Windows package family (Name_PublisherID) of a
// Windows desktop asset, "" for anything else.
func (a Asset) PackageFamilyName() string {
	if a.PackageName == "" || a.PackagePublisherID == "" {
		return ""
	}
	return a.PackageName + "_" + a.PackagePublisherID
}

// PlatformName is the platform the asset installs on, macOS when unset.
func (a Asset) PlatformName() string {
	if a.Platform == "" {
		return PlatformMacOS
	}
	return a.Platform
}

// bundleNames lists every name the asset's bundle may carry, BundleName first.
func (a Asset) bundleNames() []string {
	return append([]string{a.BundleName}, a.BundleAliases...)
}

// IsBundle reports whether the asset installs an application bundle.
func (a Asset) IsBundle() bool {
	return a.TargetID == TargetCodexDesktop || a.TargetID == TargetClaudeDesktop || a.TargetID == TargetWorkBuddyDesktop
}

// Primary returns the preferred download source.
func (a Asset) Primary() Source {
	if len(a.Sources) == 0 {
		return Source{}
	}
	return a.Sources[0]
}

// Host returns the primary download host for display.
func (a Asset) Host() string {
	return a.Primary().Host()
}

// FallbackHosts lists the hosts of every non-primary source for display.
func (a Asset) FallbackHosts() []string {
	hosts := make([]string, 0, len(a.Sources))
	for index, source := range a.Sources {
		if index == 0 {
			continue
		}
		hosts = append(hosts, source.Host())
	}
	return hosts
}

// Validate checks the asset is internally consistent.
func (a Asset) Validate() error {
	if !validTarget(a.TargetID) || (a.Arch != ArchARM64 && a.Arch != ArchX64) ||
		(a.Platform != "" && a.Platform != PlatformMacOS && a.Platform != PlatformWindows) ||
		!versionPattern.MatchString(a.Version) || len(a.Sources) == 0 ||
		(a.Source != SourceOfficialOpenAI && a.Source != SourceOfficialAnthropic && a.Source != SourceOfficialTencent) ||
		(a.Source == SourceOfficialTencent) != (a.TargetID == TargetWorkBuddyDesktop) ||
		(a.BinarySHA256 != "" && !sha256Pattern.MatchString(a.BinarySHA256)) {
		return ErrInvalidManifest
	}
	windows := a.PlatformName() == PlatformWindows
	if a.IsBundle() {
		if windows {
			// A Windows desktop asset is identified by its package identity
			// and signer; the macOS bundle facts must be absent.
			packageOK := bundleIDPattern.MatchString(a.PackageName) && publisherIDPattern.MatchString(a.PackagePublisherID)
			if a.TargetID == TargetWorkBuddyDesktop {
				packageOK = a.PackageName == "" && a.PackagePublisherID == "" && !a.RequiresElevation
			}
			if !packageOK ||
				strings.TrimSpace(a.SignerName) == "" || strings.ContainsAny(a.SignerName, "\r\n\x00") ||
				a.BinarySHA256 != "" || a.BundleName != "" || len(a.BundleAliases) != 0 || a.BundleIdentifier != "" || a.TeamIdentifier != "" {
				return ErrInvalidManifest
			}
		} else if !bundleNamePattern.MatchString(a.BundleName) || !bundleIDPattern.MatchString(a.BundleIdentifier) ||
			!teamIDPattern.MatchString(a.TeamIdentifier) || a.BinarySHA256 != "" ||
			a.PackageName != "" || a.PackagePublisherID != "" || a.SignerName != "" || a.RequiresElevation {
			return ErrInvalidManifest
		}
		seen := map[string]bool{a.BundleName: true}
		for _, alias := range a.BundleAliases {
			if !bundleNamePattern.MatchString(alias) || seen[alias] {
				return ErrInvalidManifest
			}
			seen[alias] = true
		}
	} else if a.BundleName != "" || len(a.BundleAliases) != 0 || a.BundleIdentifier != "" || a.TeamIdentifier != "" ||
		a.PackageName != "" || a.PackagePublisherID != "" || a.SignerName != "" || a.RequiresElevation {
		return ErrInvalidManifest
	}
	for _, source := range a.Sources {
		if err := source.Validate(); err != nil {
			return err
		}
		bundleLayout := source.Layout == LayoutAppBundleZip || source.Layout == LayoutAppBundleDMG || source.Layout == LayoutMSIX || source.Layout == LayoutUserInstaller
		if bundleLayout != a.IsBundle() || source.Layout == LayoutHostBundleTarZst || source.Layout == LayoutHostBinaryNPMTgz ||
			source.Layout == LayoutHostBinaryZst {
			return ErrInvalidManifest
		}
		// The package tree is the Codex CLI's install unit; no other target
		// installs a directory.
		if source.Layout == LayoutTarballTree && a.TargetID != TargetCodexCLI {
			return ErrInvalidManifest
		}
		// Packages are a Windows thing, bundles a macOS thing.
		if (source.Layout == LayoutUserInstaller) != (windows && a.TargetID == TargetWorkBuddyDesktop) {
			return ErrInvalidManifest
		}
		if a.IsBundle() && (source.Layout == LayoutMSIX || source.Layout == LayoutUserInstaller) != windows {
			return ErrInvalidManifest
		}
	}
	return nil
}

// Tencent publishes the exact URL and SHA-256 for each installer via
// https://www.workbuddy.cn/v2/update?platform=workbuddy-<platform>.
func workBuddyAsset(platform, arch, releasePlatform, extension string, size int64, digest string) Asset {
	const release = "5.11.3.43806934-ecace0f7"
	asset := Asset{TargetID: TargetWorkBuddyDesktop, Platform: platform, Arch: arch,
		Version: LockedWorkBuddyVersion, Source: SourceOfficialTencent}
	layout := LayoutAppBundleZip
	if platform == PlatformWindows {
		layout = LayoutUserInstaller
		asset.SignerName = "Tencent Technology (Shenzhen) Company Limited"
	} else {
		asset.BundleName = "WorkBuddy.app"
		asset.BundleIdentifier = "com.tencent.workbuddy.mac"
		asset.TeamIdentifier = "FN2V63AD2J"
	}
	asset.Sources = []Source{{Kind: SourceKindOfficial, Layout: layout, Size: size, SHA256: digest,
		URL: "https://download.codebuddy.cn/workbuddy/saas/" + releasePlatform + "/WorkBuddy-" + releasePlatform + "-" + release + extension}}
	return asset
}

// DefaultAssets returns the locked release assets for macOS and Windows.
func DefaultAssets() []Asset {
	const (
		codexNPMARM64   = "codex-" + LockedCodexVersion + "-darwin-arm64.tgz"
		codexNPMX64     = "codex-" + LockedCodexVersion + "-darwin-x64.tgz"
		claudeNPMARM    = "claude-code-darwin-arm64-" + LockedClaudeVersion + ".tgz"
		claudeNPMX64    = "claude-code-darwin-x64-" + LockedClaudeVersion + ".tgz"
		codexNPMWinX64  = "codex-" + LockedCodexVersion + "-win32-x64.tgz"
		claudeNPMWinX64 = "claude-code-win32-x64-" + LockedClaudeVersion + ".tgz"
		// Signed offline DMGs and MSIX include the workspace and Claude Code.
		claudeOfflineBase = "https://downloads.claude.ai/releases-offline/"
		claudeOfflineFile = "/19.9903.1/Claude-f254c3e77c997354f53c20415f7be138de1bcb8e-offline"
		codexDesktopARM   = "https://persistent.oaistatic.com/codex-app-prod/ChatGPT-darwin-arm64-" + LockedCodexDesktopVersion + ".zip"
		codexDesktopX64   = "https://persistent.oaistatic.com/codex-app-prod/ChatGPT-darwin-x64-" + LockedCodexDesktopVersion + ".zip"
	)
	claudeDesktop := func(arch string, size int64, digest string) Asset {
		return Asset{
			TargetID: TargetClaudeDesktop, Arch: arch, Version: LockedClaudeDesktopVersion, Source: SourceOfficialAnthropic,
			MinOS: "13.0", BundleName: "Claude.app", BundleIdentifier: "com.anthropic.claudefordesktop", TeamIdentifier: "Q6L2SF6YDW",
			Sources: []Source{{Kind: SourceKindOfficial, Layout: LayoutAppBundleDMG,
				URL: claudeOfflineBase + "darwin/" + arch + claudeOfflineFile + ".dmg", Size: size, SHA256: digest}},
		}
	}
	codexDesktop := func(arch, url string, size int64, sha256 string) Asset {
		return Asset{
			TargetID: TargetCodexDesktop, Arch: arch, Version: LockedCodexDesktopVersion, Source: SourceOfficialOpenAI,
			MinOS: "13.0", BundleName: "Codex.app", BundleAliases: []string{"ChatGPT.app"}, BundleIdentifier: "com.openai.codex", TeamIdentifier: "2DC432GLL2",
			Sources: []Source{{Kind: SourceKindOfficial, Layout: LayoutAppBundleZip, URL: url, Size: size, SHA256: sha256}},
		}
	}
	assets := []Asset{
		// Codex CLI is installed as the publisher's package tree (bin/codex,
		// bin/codex-code-mode-host, codex-path/rg, codex-resources/), which
		// only the @openai/codex platform tarballs carry; the GitHub release
		// archives hold the bare codex binary and are no longer a source.
		// registry.npmjs.org is OpenAI's own channel, npmmirror the mainland
		// China fallback subject to the same digest check.
		{
			TargetID: TargetCodexCLI, Arch: ArchARM64, Version: LockedCodexVersion, Source: SourceOfficialOpenAI,
			BinarySHA256: "cc8389183181e651fcab5c92413918be51dfaf8fda5b03fb610dd52546fff377",
			Sources: []Source{
				{
					Kind: SourceKindNPMRegistry, Layout: LayoutTarballTree, Member: "package/vendor/aarch64-apple-darwin",
					URL:    "https://registry.npmjs.org/@openai/codex/-/" + codexNPMARM64,
					Size:   141270815,
					SHA256: "36c1be20358cb69de2152265ebede052e9fc5cc0160f26a739d429e87cebe357",
				},
				{
					Kind: SourceKindNPMMirror, Layout: LayoutTarballTree, Member: "package/vendor/aarch64-apple-darwin",
					URL:    "https://registry.npmmirror.com/@openai/codex/-/" + codexNPMARM64,
					Size:   141270815,
					SHA256: "36c1be20358cb69de2152265ebede052e9fc5cc0160f26a739d429e87cebe357",
				},
			},
		},
		{
			TargetID: TargetCodexCLI, Arch: ArchX64, Version: LockedCodexVersion, Source: SourceOfficialOpenAI,
			BinarySHA256: "c55dde71aca623ba749c57dd0ef70415d7d0f64a952ba4c247b42ccde6306a97",
			Sources: []Source{
				{
					Kind: SourceKindNPMRegistry, Layout: LayoutTarballTree, Member: "package/vendor/x86_64-apple-darwin",
					URL:    "https://registry.npmjs.org/@openai/codex/-/" + codexNPMX64,
					Size:   152428509,
					SHA256: "6b2129bbbca3acd3cc297a2d882c6a011cc4b10666331afa5bff750108d5c8ef",
				},
				{
					Kind: SourceKindNPMMirror, Layout: LayoutTarballTree, Member: "package/vendor/x86_64-apple-darwin",
					URL:    "https://registry.npmmirror.com/@openai/codex/-/" + codexNPMX64,
					Size:   152428509,
					SHA256: "6b2129bbbca3acd3cc297a2d882c6a011cc4b10666331afa5bff750108d5c8ef",
				},
			},
		},
		{
			TargetID: TargetClaudeCLI, Arch: ArchARM64, Version: LockedClaudeVersion, Source: SourceOfficialAnthropic,
			BinarySHA256: "65f4f3b6c732e4207d2aec33a56242f7d56174de531c76ac7ac5af402dc62136",
			Sources: []Source{
				{
					Kind: SourceKindOfficial, Layout: LayoutBareBinary,
					URL:    "https://downloads.claude.ai/claude-code-releases/" + LockedClaudeVersion + "/darwin-arm64/claude",
					Size:   319535184,
					SHA256: "65f4f3b6c732e4207d2aec33a56242f7d56174de531c76ac7ac5af402dc62136",
				},
				{
					Kind: SourceKindNPMRegistry, Layout: LayoutTarballMember, Member: "package/claude",
					URL:    "https://registry.npmjs.org/@anthropic-ai/claude-code-darwin-arm64/-/" + claudeNPMARM,
					Size:   149868428,
					SHA256: "022e14d9e7f2030a5acc16079d325dbe34c320014bc54a6b219f5a3e2d9da3b1",
				},
				{
					Kind: SourceKindNPMMirror, Layout: LayoutTarballMember, Member: "package/claude",
					URL:    "https://registry.npmmirror.com/@anthropic-ai/claude-code-darwin-arm64/-/" + claudeNPMARM,
					Size:   149868428,
					SHA256: "022e14d9e7f2030a5acc16079d325dbe34c320014bc54a6b219f5a3e2d9da3b1",
				},
			},
		},
		{
			TargetID: TargetClaudeCLI, Arch: ArchX64, Version: LockedClaudeVersion, Source: SourceOfficialAnthropic,
			BinarySHA256: "f82a20200d901a49b42fcfba618eabcce33c6f51858f96220ab3c6634bc63fba",
			Sources: []Source{
				{
					Kind: SourceKindOfficial, Layout: LayoutBareBinary,
					URL:    "https://downloads.claude.ai/claude-code-releases/" + LockedClaudeVersion + "/darwin-x64/claude",
					Size:   298533872,
					SHA256: "f82a20200d901a49b42fcfba618eabcce33c6f51858f96220ab3c6634bc63fba",
				},
				{
					Kind: SourceKindNPMRegistry, Layout: LayoutTarballMember, Member: "package/claude",
					URL:    "https://registry.npmjs.org/@anthropic-ai/claude-code-darwin-x64/-/" + claudeNPMX64,
					Size:   148985822,
					SHA256: "fb60409d228f225ae86486bcad4c42820203281d6b8c5b347ff7669ac1f25825",
				},
				{
					Kind: SourceKindNPMMirror, Layout: LayoutTarballMember, Member: "package/claude",
					URL:    "https://registry.npmmirror.com/@anthropic-ai/claude-code-darwin-x64/-/" + claudeNPMX64,
					Size:   148985822,
					SHA256: "fb60409d228f225ae86486bcad4c42820203281d6b8c5b347ff7669ac1f25825",
				},
			},
		},
		// Windows x64 CLIs follow the macOS ones (tests index the first four
		// and the last entry). Codex is the same package tree as on macOS
		// (bin/codex.exe, bin/codex-code-mode-host.exe, codex-path/rg.exe,
		// codex-resources/).
		{
			TargetID: TargetCodexCLI, Platform: PlatformWindows, Arch: ArchX64, Version: LockedCodexVersion, Source: SourceOfficialOpenAI,
			BinarySHA256: "93964f27dbf1e66e88abb933a8dc31e8e8985228ed3a12d001edff8753d082c2",
			Sources: []Source{
				{
					Kind: SourceKindNPMRegistry, Layout: LayoutTarballTree, Member: "package/vendor/x86_64-pc-windows-msvc",
					URL:    "https://registry.npmjs.org/@openai/codex/-/" + codexNPMWinX64,
					Size:   165841936,
					SHA256: "f519573db75b9a5174d8e28339e7a5d523c663ab5d66b1fdaee822092324dcc3",
				},
				{
					Kind: SourceKindNPMMirror, Layout: LayoutTarballTree, Member: "package/vendor/x86_64-pc-windows-msvc",
					URL:    "https://registry.npmmirror.com/@openai/codex/-/" + codexNPMWinX64,
					Size:   165841936,
					SHA256: "f519573db75b9a5174d8e28339e7a5d523c663ab5d66b1fdaee822092324dcc3",
				},
			},
		},
		{
			TargetID: TargetClaudeCLI, Platform: PlatformWindows, Arch: ArchX64, Version: LockedClaudeVersion, Source: SourceOfficialAnthropic,
			BinarySHA256: "04bb534359956e47bd24441143fa86687b55054b6fc4ed7951ae7428589a655a",
			Sources: []Source{
				{
					Kind: SourceKindOfficial, Layout: LayoutBareBinary,
					URL:    "https://downloads.claude.ai/claude-code-releases/" + LockedClaudeVersion + "/win32-x64/claude.exe",
					Size:   309195424,
					SHA256: "04bb534359956e47bd24441143fa86687b55054b6fc4ed7951ae7428589a655a",
				},
				{
					Kind: SourceKindNPMRegistry, Layout: LayoutTarballMember, Member: "package/claude.exe",
					URL:    "https://registry.npmjs.org/@anthropic-ai/claude-code-win32-x64/-/" + claudeNPMWinX64,
					Size:   158210331,
					SHA256: "0d45c91d57a09a3c9a657395bab704e1a03701e1969ba460607318980982fc4e",
				},
				{
					Kind: SourceKindNPMMirror, Layout: LayoutTarballMember, Member: "package/claude.exe",
					URL:    "https://registry.npmmirror.com/@anthropic-ai/claude-code-win32-x64/-/" + claudeNPMWinX64,
					Size:   158210331,
					SHA256: "0d45c91d57a09a3c9a657395bab704e1a03701e1969ba460607318980982fc4e",
				},
			},
		},
		// Desktop applications are appended so the CLI asset order above stays stable.
		workBuddyAsset(PlatformMacOS, ArchARM64, "darwin-arm64", ".zip", 449759259, "26a9e617c30bff038efb651ee5fc8eec7c188c37ec0f32231726793302a91156"),
		workBuddyAsset(PlatformMacOS, ArchX64, "darwin-x64", ".zip", 477328376, "0e3764bb07c868a31ea367903bdbfc432a19578ab80b0e5563e01507d74355c7"),
		workBuddyAsset(PlatformWindows, ArchX64, "win32-x64-user", ".exe", 459823168, "2fd40059eea2f9a2d641c675a66f2476d71b49d9eb32f19db8c318768133b56b"),
		claudeDesktop(ArchARM64, 2316194497, "fe6ebd0506bd640a67a53df69ac487b89f65011ea59e276508032b50ad3b1042"),
		claudeDesktop(ArchX64, 2399717035, "1b463291c02ac95d273d673ab3fc8d4c7645f64aa568aff97bb5e3beca141aa4"),
		codexDesktop(ArchARM64, codexDesktopARM, 687680377, "8953b2422557bb9b72d8174b7c8475bbb3d36266b88bd142178b6cdfe3b5c29c"),
		codexDesktop(ArchX64, codexDesktopX64, 712868161, "cba4943041560481711cc36e8b633bb5541792222d1428e397b36938dfae2525"),
		// Use the versioned MSIX URLs from the publishers. OpenAI's top-level
		// ChatGPT-x64.msix changes independently of the compiled size and hash.
		{
			TargetID: TargetClaudeDesktop, Platform: PlatformWindows, Arch: ArchX64, Version: LockedClaudeDesktopVersionWindows, Source: SourceOfficialAnthropic,
			MinOS: "10.0.19041", PackageName: "Claude", PackagePublisherID: "pzs8sxrjxfjjc", SignerName: "Anthropic, PBC", RequiresElevation: true,
			Sources: []Source{{Kind: SourceKindOfficial, Layout: LayoutMSIX,
				URL: claudeOfflineBase + "win32/x64" + claudeOfflineFile + ".msix", Size: 2573205519, SHA256: "dec388f1cdf8d482009af91bda2b326d3c8e44989b7f4a5d1dba82e70ac588ff"}},
		},
		{
			TargetID: TargetCodexDesktop, Platform: PlatformWindows, Arch: ArchX64, Version: LockedCodexDesktopVersionWindows, Source: SourceOfficialOpenAI,
			MinOS: "10.0.19041", PackageName: "OpenAI.Codex", PackagePublisherID: "2p2nqsd0c76g0", SignerName: "50BDFD77-8903-4850-9FFE-6E8522F64D5B", RequiresElevation: true,
			Sources: []Source{
				{
					Kind: SourceKindOfficial, Layout: LayoutMSIX,
					URL:    "https://persistent.oaistatic.com/codex-app-prod/releases/" + LockedCodexDesktopVersionWindows + ".0/ChatGPT-x64.msix",
					Size:   773568003,
					SHA256: "603e38dad5e1e50c7e206045291f786048849a28ceafc03bef57382ff04f9ef2",
				},
			},
		},
	}
	for i := range assets {
		assets[i].preferBuiltInToolMirror()
	}
	return assets
}

const toolMirrorHost = "file.zbwork.cn"

// The OSS publisher indexes desktop archives and CLI npm tarballs by their
// locked version and digest.
func (a *Asset) preferBuiltInToolMirror() {
	var kind string
	switch a.TargetID {
	case TargetCodexCLI, TargetClaudeCLI:
		kind = SourceKindNPMRegistry
	case TargetCodexDesktop, TargetClaudeDesktop:
		kind = SourceKindOfficial
	default:
		return
	}
	for _, source := range a.Sources {
		if source.Kind != kind {
			continue
		}
		arch := a.Arch
		if strings.Contains(source.URL, "/universal/") {
			arch = "universal"
		}
		location, _ := url.Parse(source.URL) // compiled-in publisher URL
		source.URL = "https://" + toolMirrorHost + "/" + path.Join("readyagent/tools", a.TargetID, a.Version, a.PlatformName(), arch, source.SHA256, path.Base(location.Path))
		source.Kind = SourceKindCommunityMirror
		a.Sources = append([]Source{source}, a.Sources...)
		return
	}
}

// Only add an R2 object that has been verified against the selected package.
// New versions from the signed catalog keep their own sources until mirrored.
func (a *Asset) preferWindowsDesktopMirror() {
	if a.PlatformName() != PlatformWindows || a.Arch != ArchX64 {
		return
	}
	if a.TargetID != TargetCodexDesktop {
		return
	}
	const filename, digest = "Codex-26.1201.5006-x64.msix", "e0c287fb14ba150802b63814d632e6cd5288b362dddbd5b85c9d4317ebe22bff"
	for _, source := range a.Sources {
		if source.Layout == LayoutMSIX && source.SHA256 == digest {
			source.Kind = SourceKindDesktopMirror
			source.URL = "https://downloads.lightarrives.com/tools/windows/x64/" + digest + "/" + filename
			fallbacks := slices.DeleteFunc(a.Sources, func(s Source) bool { return s.URL == source.URL })
			a.Sources = append([]Source{source}, fallbacks...)
			return
		}
	}
}

// HostNPMPin is a build-time pinned npmmirror tarball of the bare Claude Code
// host executable plus the exact bytes of the executable inside it. Claude
// Desktop's embedded manifest cannot stand in for the member pin: its
// platforms.<arch>.checksum/size describe Anthropic's zstd stream (claude.zst),
// not the raw executable (11914 test Mac: PUBLISHER_MISMATCH because the
// 198 MB member was compared with the 65 MB claude.zst pin).
type HostNPMPin struct {
	Source       Source
	BinarySize   int64
	BinarySHA256 string
	// Derived marks a pin built at run time from the npm registry's signed
	// package document for a host version nobody pinned in advance
	// (host_npm_derived.go). It has no executable size or hash; the tarball
	// is checked against the registry-signed sha512 and the executable
	// against Anthropic's code signature and its reported version.
	Derived bool
}

// Validate checks the pin is internally consistent.
func (p HostNPMPin) Validate() error {
	if p.Derived {
		if p.Source.Layout != LayoutHostBinaryNPMTgz || p.Source.Kind != SourceKindNPMMirror ||
			p.BinarySize != 0 || p.BinarySHA256 != "" || !sha512Pattern.MatchString(p.Source.SHA512) {
			return ErrInvalidManifest
		}
		return p.Source.Validate()
	}
	if p.Source.Layout != LayoutHostBinaryNPMTgz || p.BinarySize <= 0 || !sha256Pattern.MatchString(p.BinarySHA256) {
		return ErrInvalidManifest
	}
	return p.Source.Validate()
}

// DefaultAllowedHosts lists every host a download may touch, including the
// GitHub release and npmmirror CDN redirect targets.
func DefaultAllowedHosts() []string {
	return []string{
		"github.com",
		"objects.githubusercontent.com",
		"release-assets.githubusercontent.com",
		"gh-proxy.com",
		"ghfast.top",
		"downloads.claude.ai",
		"persistent.oaistatic.com",
		"download.codebuddy.cn",
		"downloads.lightarrives.com",
		toolMirrorHost,
		"registry.npmjs.org",
		"registry.npmmirror.com",
		"cdn.npmmirror.com",
	}
}
