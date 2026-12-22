# ReadyAgent · Windows 自动更新发布流程（WinSparkle）

完整设计见 `docs/features/F18-client-desktop-shell.md` §6。本目录是发布侧产物。

## 在 GitHub Actions 打包并签名

[Windows x64 installer](https://github.com/lightarrives/ReadyAgent/actions/workflows/windows-installer.yml) 在 GitHub 的 Windows 机器上编译和试装。Mac 用户也可以从浏览器发起。从 Mac 使用[三端发布入口](../../README.md#从-mac-一次发布三个架构)时，该入口会等待实际构建和发布任务，验证附件与下载说明，并在 R2 就绪后自动完成国内同步。独立补发仍需单独同步。

### 首次配置

Windows 客户端只接受与 `ed25519-public-key.txt` 配对的 Ed25519 签名。请从受信任的备份取得原 Windows 更新私钥。不要用 Mac 的 Sparkle 密钥或临时生成的新密钥替代。丢失原私钥时，现有客户端无法直接信任新密钥，需要另行安排用户手动安装带新公钥的版本。

1. 仓库管理员在 Settings → Environments 中创建 `windows-release`，只允许 `main` 分支部署。限制谁可以修改 main 上的工作流及签名脚本。按需要设置发布审批人。
2. 确认原 PEM 与客户端公钥匹配。请仅在受信任的设备上将它配置为该环境的 Secret `WINDOWS_UPDATE_PRIVATE_KEY`。不要将其放入源码目录、仓库级变量、工作流输入、日志或聊天中。已安装 GitHub CLI 的 Mac 可以从标准输入配置，无需 Windows 电脑。

   ```sh
   gh secret set WINDOWS_UPDATE_PRIVATE_KEY --repo lightarrives/ReadyAgent --env windows-release < /secure/path/windows-update.pem
   ```

### 发布与补发

- 发布正式 GitHub Release 时，若版本标签已包含本工作流且缺少 Windows 安装包，工作流会请求 main 构建并签名。由 GitHub Token 创建的 Release 或历史版本可手动触发。
- 手动补发时，在 Actions 里点 **Run workflow**，选择 `main`，填写已有正式 Release 的标签（如 `v1.0.22`），勾选 **publish**。不勾选时只保留 14 天的试打包产物。
- Windows 任务按标签检出应用，校验版本、静默安装、检查本地组件并启动主窗口。只有单独的发布任务能接触签名密钥。它检查标签、构建来源、摘要和公钥，使用 main 的脚本生成并验证签名，再依次上传 `SHA256SUMS-windows-x64`、EXE 和 `appcast-windows-x64.xml`。保留已有的 Mac 文件。相同文件可复用，遇到同名不同内容时停止。
- 如果签名密钥缺失或不匹配，工作流在上传到 Release 前停止。配置正确后，可趁构建产物未过期点击 **Re-run failed jobs** 复用原安装包。若同版本已有不同的 EXE，请先核对它的来源，切勿直接覆盖。
- 等 **Sync desktop installers to R2** 完成后，按[桌面端自动更新流程](../../README.md#桌面端自动更新阿里云优先github-兜底)在持有 OSS 钥匙串凭据的 Mac 上同步。以 1.0.22 为例，执行 `bash ~/.codex/skills/desktop-release/scripts/desktop.sh readyagent --version 1.0.22 --target windows --publish`。核对国内 appcast 的版本、下载地址、大小和签名，并在旧版 Windows 上测试在线升级。OSS 密钥不进入 GitHub。
- Ed25519 签名用于客户端更新验签。安装器本身未做 Authenticode 签名，手动安装时 Windows 可能提示未知发布者。

### 自动补充 Windows 发版说明

发布任务核对三个 Windows 附件后，重新读取同一 Release 的正文。它沿用下载表的列数，在 macOS 行前补入 Windows x64 下载链接和大小，在「Windows 更新」中写入构建号、升级方式、源码提交、签名清单链接和安装包 SHA-256。标题、Mac 说明、Mac 校验文件和其他附件保持原样。请避免在 Windows 发布完成后用旧的 Mac 草稿覆盖整个页面。

功能说明优先保留 Release 中已有的 `## Windows 更新` 要点。也可以在打标签前将本次确认适用于 Windows 的改动写入仓库根目录的 `CHANGELOG.md`。将下面的版本号和示例替换为本次内容。

```markdown
## ReadyAgent 1.0.22

### Windows 更新

- 在模型服务里更换并验证蜂桥 API Key 后，打开本地开发工具时自动同步到已接入蜂桥的 Codex 或 Claude。
```

任务只读取本次标签中对应版本的「Windows 更新」列表。两处都没有要点时，只说明如何下载和升级。若发布时正文发生变化，先核对 GitHub 上的最新内容，再重跑失败的发布任务。相同内容不会重复添加。

## 手动在 Windows 上打包的准备工作

### 1. WinSparkle SDK（编译时）

下载 WinSparkle release（https://github.com/vslavik/winsparkle/releases），解压后任选一种方式让 CMake 找到：

- 解压到 `apps/readyagent-app/windows/runner/third_party/WinSparkle/`（免配置，已被 .gitignore 排除），或
- 设环境变量 / CMake cache：`WINSPARKLE_DIR=<解压目录>`

目录需包含 `include/winsparkle.h` 与 `x64/WinSparkle.lib` + `x64/WinSparkle.dll`。
未配置时 Windows 不编入更新 bridge，`com.lightarrives.readyagent/update` 运行期为 MissingPlugin（不影响其余功能）。

### 2. EdDSA 签名密钥

Windows 使用独立的 Ed25519 密钥。公钥位于本目录的 `ed25519-public-key.txt`，构建时编入客户端。原 PEM 私钥需要安全备份，构建时只用公钥。

### 3. Inno Setup

安装 Inno Setup 6 和简体中文语言包，构建 Release 后用本目录的 `installer.iss` 生成 EXE，例如 `iscc /DMyAppVersion=1.0.6 installer.iss`。安装器会检查产物中是否包含 WinSparkle.dll。

## 发布更新

使用最终 EXE 生成签名清单，并将两者上传到同一版本的 GitHub Release。命令和命名规则见[桌面端发布流程](../../README.md#桌面端自动更新阿里云优先github-兜底)。
