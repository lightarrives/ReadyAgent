# ReadyAgent · Windows 自动更新发布流程（WinSparkle）

完整设计见 `docs/features/F18-client-desktop-shell.md` §6。本目录是发布侧产物。

## 在 GitHub Actions 打包

发布正式版 GitHub Release 时，[Windows x64 installer](https://github.com/lightarrives/ReadyAgent/actions/workflows/windows-installer.yml) 会自动运行。已有版本可在该页面点 **Run workflow**，选择 `main`，填写已有标签（例如 `v1.0.22`）。手动打包使用所选标签的应用代码和 main 的构建脚本。请在运行摘要中核对源码提交和构建号。

工作流在 Windows x64 上编译、静默安装并检查本地组件。通过后，从运行页面的 **Artifacts** 下载 ZIP，解压得到 EXE 和 `SHA256SUMS`，保留期为 14 天。用 PowerShell 执行 `Get-FileHash .\ReadyAgent_1.0.22_windows_x64.exe -Algorithm SHA256`，将结果与校验文件和运行摘要比对。

试打包不会上传到 Release 或 OSS，也不会推送客户端更新。安装包未做 Authenticode 签名，Windows 可能提示未知发布者。正式更新前，在受信任的 Windows 发布机核对最终 EXE，再按下文生成签名清单。私钥留在发布机，OSS 凭据留在 Mac 钥匙串，均不要放进仓库、Actions 参数、Secrets 或构建产物。

## 一次性准备

### 1. WinSparkle SDK（编译时）

下载 WinSparkle release（https://github.com/vslavik/winsparkle/releases），解压后任选一种方式让 CMake 找到：

- 解压到 `apps/readyagent-app/windows/runner/third_party/WinSparkle/`（免配置，已被 .gitignore 排除），或
- 设环境变量 / CMake cache：`WINSPARKLE_DIR=<解压目录>`

目录需包含 `include/winsparkle.h` 与 `x64/WinSparkle.lib` + `x64/WinSparkle.dll`。
未配置时 Windows 不编入更新 bridge，`com.lightarrives.readyagent/update` 运行期为 MissingPlugin（不影响其余功能）。

### 2. EdDSA 签名密钥

Windows 使用独立的 Ed25519 密钥。公钥位于本目录的 `ed25519-public-key.txt`，构建时编入客户端。发布机保管对应的 PEM 私钥。

### 3. Inno Setup

安装 Inno Setup 6 和简体中文语言包，构建 Release 后用本目录的 `installer.iss` 生成 EXE，例如 `iscc /DMyAppVersion=1.0.6 installer.iss`。安装器会检查产物中是否包含 WinSparkle.dll。

## 发布更新

使用最终 EXE 生成签名清单，并将两者上传到同一版本的 GitHub Release。命令和命名规则见[桌面端发布流程](../../README.md#桌面端自动更新阿里云优先github-兜底)。
