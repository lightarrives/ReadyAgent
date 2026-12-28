# Claude 中文完整离线组件

ReadyAgent 使用原有 Claude 行。官方账号仍启动原版，第三方配置校验通过后从用户目录启动汉化组件。macOS 汉化版使用独立的用户目录和钥匙串服务。Windows 仍沿用原有数据目录，请先退出另一份 Claude。Bridge 保留原来的凭证助手、服务商恢复和模型列表刷新逻辑，只有受管配置会写入 `disableAutoUpdates`。不修改官方应用文件、系统更新策略、WindowsApps、Claude CLI 或权限模式。官方程序独立运行时及恢复官方后的更新由官方管理。

发布单位为系统、架构、Claude 版本和 ZIP 的 SHA-256。Bridge 内置的 [版本锁](../../internal/install/claude_zh_releases.json) 决定可用的构建。没有锁的架构继续使用原有流程，不能用测试包填充生产版本锁。新版本的组件随更新后的 Bridge 分发。官方账号始终启动原版。第三方服务使用独立的已签名汉化包，官方应用升级不改变这个选择。只在汉化组件之间检查降级。

## 构建

使用干净工作目录和经过校验的同架构 Electron 45.8.2 官方发行目录（含 version 文件）、Node 24、@electron/asar 4.0.1、Python 3.11 或更新版。asar 参数为该包 bin/asar.mjs 的绝对路径，使用 node 执行。先核对运行时发布方的 SHA-256、平台和架构。工作目录要有足够空间同时保存完整包、解压文件和 ZIP。以下命令从本目录运行。源文件和输出目录分开，输出目录必须尚不存在。

macOS 以 arm64 为例，Intel 需提供对应 x64 的官方离线包和运行时。

```sh
python3 prepare.py /Volumes/Claude/Claude.app "$ELECTRON_DIR" "$STAGE" --arch arm64 --version 19.56994.1 --asar "$ASAR_JS"
python3 sign_mac.py "$STAGE"
```

经授权后使用发布机钥匙串已有的 Developer ID 和 notarytool 配置。公证状态必须为 Accepted，失败时停止。此步骤会把构建提交给 Apple。

```sh
ditto -c -k --norsrc --keepParent "$STAGE/ReadyAgent Claude.app" "$STAGE/notarize.zip"
xcrun notarytool submit "$STAGE/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$STAGE/ReadyAgent Claude.app"
python3 package.py "$STAGE"
```

Windows x64 使用已正常注册的 Anthropic 官方完整离线 MSIX，保留其 Cowork 系统服务。使用隔离的 Windows 测试账户。签名证书由 Windows 发布机管理，需 Authenticode 证书，ReadyAgent 升级签名无法代替它。

```powershell
$source = (Get-AppxPackage -Name Claude | Where-Object PackageFamilyName -eq 'Claude_pzs8sxrjxfjjc').InstallLocation
python prepare.py "$source" "$env:ELECTRON_DIR" "$env:STAGE" --arch x64 --version 19.56994.1 --asar "$env:ASAR_JS"
signtool sign /sha1 "$env:SIGNING_THUMBPRINT" /fd SHA256 /tr "$env:TIMESTAMP_URL" /td SHA256 "$env:STAGE\app\ClaudeZH.exe"
signtool verify /pa "$env:STAGE\app\ClaudeZH.exe"
python package.py "$env:STAGE" --subject "$env:SIGNING_CN"
```

每步成功再进行下一步。若 WindowsApps 访问被拒绝，请停止并报告。不要获取目录所有权、替换系统服务或关闭签名验证。Windows 的库存清单覆盖 EXE、ASAR、DLL 和预置镜像，打包后不能再改其中任何文件。

## 联调与启用

1. `package.py` 输出 `release.json`、`claude-zh-offline.zip` 和对应对象路径。确认来源、再分发授权、目标架构、版本、签名和预置内容。只使用可信构建机本次输出的文件。不要接收用户提供的 release.json。
2. 在构建机运行 `python3 lock.py <stage> --preload` 预放已签名 ZIP 并重新构建客户端。macOS 的本机锁位于 Git 忽略的 `output/claude-zh/<仓库版本锁摘要>.json`。只有本机 Debug 的临时签名构建会把它编进 Bridge，Release 和 Profile 始终使用仓库版本锁。仓库版本锁改变后，旧的本机锁自动失效。需要停用时移走本机锁，再重新构建客户端。Windows 预放仍需在隔离工作树执行，测试锁不得混入发布。
3. 新安装、安装后检查、启动维护和进入工具页均走原有组件预置入口。完整组件已包含 Claude Code 宿主和 Cowork VM 预置资源。升级前检查占用、磁盘空间和包摘要，解压到独立目录并验证发布者，通过后替换 current。旧实例正在运行时完全退出并重试。运行时目录位于用户目录下的 `Library/Application Support`（Mac）或 `AppData/Local`（Windows）中的 `com.lightarrives.readyagent/local-coding-tools/claude-zh`。
4. 正式分发需另行授权。先上传并回读验证对应路径的 ZIP，再用 `python lock.py <stage>` 逐架构更新发布分支的版本锁，复核差异后构建 Bridge。锁中只保存版本、平台、大小、哈希和 Windows 公开签名信息。离线资源不保证所有登录、扩展、远程功能完全离线。未做实机验收的平台不要启用。
5. 翻译匹配消息 ID 和英文摘要，保留代码、未匹配的变量及动态内容。译文来源许可见 [LICENSE.translation](LICENSE.translation)。升级时逐版复核界面、网络依赖及委托给系统服务的行为。运行 `python -m unittest discover` 和 Bridge 的 `go test ./...`，并按 [Windows 复测提示词](WINDOWS-TEST.md) 验收。

## macOS 镜像下载安装测试

在已安装官方 Claude 的 Mac 上，从 Bridge 根目录执行以下命令。架构必须匹配版本锁，官方版可以高于锁定版本。测试会下载完整 ZIP，请将 TMPDIR 指向有足够空间容纳下载、解压和校验文件的本地磁盘。

```sh
READYAGENT_CLAUDE_ZH_SMOKE=1 go test -count=1 -timeout 55m -v -run '^TestClaudeZHMirrorInstall$' ./internal/install
```

测试在临时用户目录走实际下载、摘要检查、安装、签名校验和启动路径解析，并确认再次安装返回已安装。测试结束清理临时目录，不启动或替换现有 Claude。验证候选锁时可通过 Go 的 `-overlay` 参数将内置版本锁映射到待验收的 JSON 文件，验证通过后再更新仓库版本锁。

## 在 Mac 上从 ReadyAgent 打开本机汉化包

确认 Apple 公证通过并已装订票据后，在本目录执行下面的命令。已经有本次 `release.json` 和对应 ZIP 时跳过第一行。`--store` 避免对本机 ZIP 中已压缩的离线资源再次压缩。

```sh
python3 package.py "$STAGE" --store
python3 lock.py "$STAGE" --preload
(
  set -e
  export GO_BIN="$(cd ../.. && go env GOROOT)/bin/go"
  cfg="$(mktemp -d)"
  trap 'rm -f "$cfg/local.xcconfig" && rmdir "$cfg"' EXIT
  printf 'GO_BIN = %s\n' "$GO_BIN" >"$cfg/local.xcconfig"
  cd ../../../readyagent-app
  XCODE_XCCONFIG_FILE="$cfg/local.xcconfig" flutter build macos --debug --no-pub --dart-define=LOCAL_CODING_BRIDGE_ALLOW_UNSIGNED=true
)
```

退出旧的 ReadyAgent 和正在运行的 Claude，打开新构建的 ReadyAgent。在「本地开发工具」中确认唯一的 Claude 行选中蜂桥等第三方服务，等组件补齐后点击「打开桌面端」。核对实际进程位于 `claude-zh/current/ReadyAgent Claude.app`，标识为 `com.lightarrives.readyagent.claudezh`，再看主界面、设置和菜单。不要使用独立副本的调试开关。保留以 SHA-256 命名的本地 ZIP 可供再次修复，尚未分发的包无法从镜像重新下载。

### macOS 首次打开和隔离验收

- 构建阶段在未打包的 Electron 元数据中设置独立的产品名 `ReadyAgent Claude`。打包脚本再次读取已签名包内的 `app.asar` 校验实际产品名。旧版只改了外层应用名的构建不能使用。
- 蜂桥等第三方模式通过 `~/Library/Application Support/ReadyAgent Claude-3p` 保存数据。切换配置、模型缓存、备份记录和凭证助手与官方版分开。首次初始化仅在原有 ReadyAgent 配置完整且当前授权版本一致时沿用服务商选择。不会导入原版的登录信息、浏览器数据、会话或虚拟机状态。旧会话保留在原客户端，新会话应在汉化版重启后可见。
- 社区版沿用原有凭证管理。首次切换前读取已选服务，不预先复制密钥。切换后汉化版和 CLI 使用专属记录，官方桌面版的原助手继续用原记录。恢复官方账号后应确认再次进入工具页不会自动切回第三方。
- 在包含原版数据的 Mac 上从 ReadyAgent 打开两次。确认首次和重开时没有访问 `Claude Safe Storage` 的请求。若有，拒绝请求并停止使用该构建。请勿输入系统密码、修改钥匙串访问权限或删除旧密钥。检查实际进程、服务商切换、测试消息、历史记录和 Cowork 任务结果。验收时不在日志中收集密钥、用户会话或配置全文。

预放 ZIP 已占用的空间由系统计入。安装还会为校验用的临时 ZIP、解压目录和 2 GiB 余量预留空间。在汉化版自身目录中未发现与本包压缩镜像大小一致的 Cowork 缓存及已展开的磁盘时，另留至少 10 GiB。文件大小只用于预算。

### macOS 和 Windows 汉化版启动校验

- 安装或升级时校验 ZIP 长度和 SHA-256。macOS 解压后执行完整代码签名验证（含嵌套代码、团队和应用标识）及 Gatekeeper 评估。校验前后目录一致才会把校验记录写到应用包外的 `current/.verified-v1`。旧安装首次打开时补验一次。
- macOS 再次打开时核对固定目录、版本锁、预置组件和整个应用目录的文件元数据（含相对路径、设备、inode、权限、长度、修改和状态变动时间），并由系统工具验证主程序代码签名与开发者身份。记录缺失、失效或元数据变动时重新完整校验。签名失败或校验期间文件改变会阻止本次启动。记录写入失败时下次仍需完整校验。
- Windows 安装、升级及旧安装首次补验时，按内置摘要核对 inventory.json、逐文件验证 SHA-256 并验证 ClaudeZH.exe 的 Authenticode 签名及发布者。记录绑定发布版本、包摘要、签名者、清单和文件系统元数据。
- Windows 再次打开时仍从固定目录核对预置资源、清单摘要和主程序 SHA-256，前后两次核对目录中的名称、卷、文件 ID、大小、属性、创建时间、写入时间和状态变更时间。未变动时省去完整资源哈希和 PowerShell 验签。缺少记录、文件变动或文件系统不能提供有效的文件 ID 或变更时间时执行完整校验。拒绝重解析点、硬链接文件、校验中发生变动或与发布清单不符的组件。
- 此记录只用于本机加速，无法防御已控制同一系统账户且能同时伪造记录和改写资源的程序。如怀疑资源被篡改，退出汉化版并移走该记录，再从 ReadyAgent 打开以强制完整复验。不要关闭系统安全策略。
- 验收时完全退出汉化版，从 ReadyAgent 里点击打开，分别记录进程启动、窗口出现和输入框可用的耗时。首次补验与后续启动分开统计。
