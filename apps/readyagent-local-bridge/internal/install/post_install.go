package install

import (
	"context"
	"errors"
	"strings"

	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/claudecode"
	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/detect"
	"github.com/lightarrives/ReadyAgent/apps/readyagent-local-bridge/internal/operation"
)

// Keep the public operation code, including for CLI switches that restore
// a launcher. The nested detection detail is already safe for diagnostics.
func switchDetectionFailure(targetID, mode string, err error) error {
	var failure *operation.Failure
	code := installCode(targetID, switchFailure(mode))
	if errors.As(err, &failure) {
		return operation.FailDetail(code, failure.Detail, err)
	}
	return operation.Fail(code, err)
}

// Never include raw probe errors, paths or unvalidated version output.
func (m *Manager) postInstallIssue(ctx context.Context, asset Asset, state detect.State, err error) string {
	switch {
	case errors.Is(err, context.DeadlineExceeded), errors.Is(err, detect.ErrProbeTimeout), strings.HasSuffix(state.ErrorCode, "-TIMEOUT"):
		return "安装后读取版本或验证签名超时，请稍后重新检测。"
	case err != nil:
		return "安装后无法读取本机安装状态，请重新检测。"
	case state.UIState == detect.UIStateNotInstalled:
		return "安装后在受支持的位置未找到程序，请检查安装目录。"
	case strings.HasSuffix(state.ErrorCode, "-UNTRUSTED_PATH"), strings.HasSuffix(state.ErrorCode, "-BUNDLED_LAUNCHER"):
		return "安装路径或来源未通过校验，请检查是否存在同名程序或启动脚本。"
	case strings.HasSuffix(state.ErrorCode, "-LAYOUT_INCOMPLETE"):
		return "安装目录缺少必要的运行文件，请修复安装。"
	case strings.HasSuffix(state.ErrorCode, "-VERSION_UNKNOWN"):
		return "无法识别已安装程序的版本，请重新检测。"
	case strings.HasSuffix(state.ErrorCode, "-PLATFORM_UNSUPPORTED"):
		return "当前系统或处理器架构不支持此安装包，请检查系统要求。"
	case strings.HasSuffix(state.ErrorCode, "-DAMAGED"):
		return "已找到程序，但未通过启动或签名检查，请修复安装。"
	case state.UIState != detect.UIStateInstalledUnmanaged:
		return "安装后程序未通过本地完整性或版本检测，请重新检测。"
	case state.InstallSource != detect.SourceOfficial:
		return "检测到的程序来自其他安装来源，请检查是否存在多个版本。"
	case state.InstalledVersion != asset.Version:
		if len(state.InstalledVersion) <= 40 && versionPattern.MatchString(state.InstalledVersion) && versionPattern.MatchString(asset.Version) {
			return "预期版本 " + asset.Version + "，实际检测到 " + state.InstalledVersion + "，请检查是否存在多个版本。"
		}
		return "检测到的版本与安装目标不一致，请检查是否存在多个版本。"
	case !asset.claudeOffline() || offlineReady(state):
		return ""
	}
	// The localized reporter intentionally replaces the stock component
	// list. Only during post-install verification, re-resolve the trusted
	// stock app and inspect its own embedded files. A ready Chinese copy
	// cannot vouch for the official app, and vice versa.
	for _, c := range state.Components {
		if c.ID != ClaudeZHComponent {
			continue
		}
		if m.resolveInstallation == nil || state.InstallationID == "" {
			return "无法确定 Claude 官方客户端的安装位置，请重新检测。"
		}
		app, resolveErr := m.resolveInstallation(ctx, asset.TargetID, state.InstallationID)
		if resolveErr != nil || app.InstallationID != state.InstallationID || app.TargetID != asset.TargetID ||
			app.Source != detect.SourceOfficial || app.Version != asset.Version {
			return "无法再次确认 Claude 官方客户端的位置、来源或版本，请重新检测。"
		}
		if claudecode.HasPreseed(app.RealPath, asset.Arch) {
			return ""
		}
		break
	}
	return "未检测到完整的 Claude 官方离线运行组件或工作区资源，请修复安装。"
}
