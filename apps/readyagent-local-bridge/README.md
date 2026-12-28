# readyagent-local-bridge

F31 本地编程工具的确定性桌面伴生二进制。当前已实现 macOS 上的严格 stdio JSON-RPC、Codex CLI / Claude Code CLI 只读发现、设备身份与 Keychain 授权保存、短期凭据 helper、隔离配置、项目 bookmark、单次启动 ticket、原生 Terminal consumer，以及由 readyagent-app Xcode build phase 生成的 app-like nested helper 打包。

## 桌面端默认语言

仅在用户通过 ReadyAgent 选择第三方模型服务后启用桌面端汉化。使用官方账号时，安装、检测和启动均不初始化语言偏好或离线语言缓存。已保存第三方密钥不代表正在使用该服务。旧版本已经写入且没有原值记录的语言设置保持现状，避免猜测用户原先的选择。

- Codex 直接使用原版应用。首次切换桌面端时，随服务配置写入 `[desktop]` 下的 `localeOverride = "zh-CN"`，在同一份切换记录里保存之前的语言。恢复官方时只撤销 ReadyAgent 加入的覆盖值，原来没有设置则恢复默认。用户在切换后自行更改的语言优先保留。单独切换 CLI 不写桌面端语言，后续检测到共用配置的桌面端时再按需补齐。
- 官方 Codex 内置中文资源。首次无法访问官方配置服务时，单独写语言偏好可能仍显示英文。Bridge 在检测和启动时检查本机用户的语言缓存，补齐未登录和 API Key 模式的语言层。macOS 使用 `~/Library/Application Support/Codex`，Windows 使用 `%APPDATA%\Codex`，也识别已存在的 MSIX 重定向目录。不会分发其他用户的缓存、账号或密钥。
- Codex 正在运行、数据库被锁、格式无法识别或本机标识冲突时跳过写入，不阻断打开。完全退出后从 ReadyAgent 重新打开可重试。升级后缺失的同格式缓存会重建，已有其他语言选择会保留。已索引到 IndexedDB 的远程配置优先。
- 语言层和缓存键依赖官方实现。升级安装源前请在 Mac 和 Windows 分别使用隔离目录，阻断官方配置服务，验证首次打开、退出重开、旧用户补齐、服务商切回以及未知缓存格式下的正常启动。检查实际界面，不能只看 TOML。
- Claude 只在当前启用的第三方配置目录的 `config.json` 中初始化 `"locale": "zh-Hans"`，保留已有的非英语偏好。macOS 上只要对应架构有已发布的独立汉化组件，所有通过 ReadyAgent 切换的第三方服务都使用 `ReadyAgent Claude-3p`，官方客户端升级不影响汉化组件的检测、补装和启动。没有对应构建的平台使用 `Claude-3p`。官方账号使用原版，不下载或提示修复中文组件。普通运行组件仍按需补齐。在 Mac 上恢复官方配置或打开原版时，若原版仍选中了旧版 ReadyAgent 管理的网关，且切换记录、配置指纹和凭证助手路径一致，会取消该网关的选中状态，并将显式的第三方登录模式切回 Claude.ai。保留原版配置库和语言偏好，跳过其他网关和已被手动修改的配置。
- [Claude 中文完整离线组件的构建、签名和升级](tools/claude_zh/README.md)覆盖 macOS arm64、x64 和 Windows x64。发布锁中没有对应构建时沿用原版。
- **仅设置语言偏好时的限制**：macOS 19.56994.1 的原生菜单包含简体中文资源，第三方模式的主界面没有。实测启动时原生菜单短暂显示中文，主界面加载后将偏好写回 `en-US`，侧栏和菜单仍是英文。初始化标记仅用于避免反复改写，不代表汉化成功。验收应在加载完成后检查实际的侧栏、菜单和设置。
- 仅设置语言偏好时不改签名包，也不下载语言补丁。Claude 独立中文组件按上述版本锁单独下载并验签。遇到文件损坏、路径不安全或并发修改时，跳过写入，保留原文件并在下次检测重试。

更新桥接依赖后，在本目录运行 `go mod vendor` 再构建本地客户端。

## 本地开发工具故障排查

切换服务时，先确认失败阶段。若只在连接检测时报错，配置可能已经生效。若写入后回读或本机探测失败，检查错误码和回滚结果，再决定是否重新切换。

诊断文件放在当前用户目录，升级客户端时可以保留。macOS 和 Windows 沿用同一相对路径。

- macOS 用 Finder 的「前往文件夹」打开 `~/Library/Application Support/com.lightarrives.readyagent/local-coding-tools/state/errors`。
- Windows 用资源管理器地址栏打开 `%USERPROFILE%\Library\Application Support\com.lightarrives.readyagent\local-coding-tools\state\errors`。

按故障时间找到 `client-*.json` 和 `bridge-*.json`。同一轮操作可以通过 `operationId` 关联。后台检测可能只有 Bridge 记录，开始通信前的错误可能只有客户端记录。上一级 `diagnostics.json` 用于界面读取各工具最近发生的问题，成功后可能清除。

客户端记录本轮操作步骤和可用的异常栈位置。Bridge 记录阶段、错误码及可取得的工具版本、来源、脱敏路径、文件和父目录模式、探测失败信息及调用栈。Windows 文件模式不代表完整 ACL。诊断历史不写请求参数、原始响应、命令输出或密钥。分享前请核对记录，仅发送本次故障对应的文件。

两类历史各保留最近 16 份，单份上限分别为 24 KiB 和 64 KiB，总计约 1.38 MiB。常规成功操作不生成历史文件，同一工具连续重复的相同检测错误 30 分钟内只记一次。

### 如何核实中转站是否返回空列表

打开桌面端失败时，下载异常弹窗里的诊断文件，查看 `bridge[].modelDiscovery`。部分自定义 Claude 接口在切换前会先检查一次，记录在 `client.modelDiscovery`。定位请求可提供 UTC 时间 `startedAt`、脱敏的 GET 地址、HTTP 状态以及服务商返回的 `requestId`。Bridge 的 `requests` 最多列出首次及最近三次请求，`attempts` 是总次数。没有请求编号时可请服务商按时间和接口查询。

- `complete=true`、`outcome=empty_data` 且 `rowsReceived=0` 表示所有分页读取成功，接口返回的 `data` 数组为空。
- `no_compatible_models` 表示服务商返回了模型，但本工具没有匹配项。`no_enabled_match` 表示切换预检没有匹配到本地启用的模型。可核对返回条数、匹配数和最多 6 个通过脱敏检查的模型 ID 样例。
- 超时、鉴权拒绝、响应格式错误及分页失败都不能作为空列表的证据。没有本次请求记录时，不能推断服务商返回了什么。

`cache=verified_same_profile` 表示沿用同一工具、服务地址和凭证版本此前成功获取的模型目录，不代表实时推理验证通过。明确拒绝访问时不会用缓存放行。打开或后台刷新遇到空列表时，客户端在 15 秒后尝试补查一次，切换配置可取消旧任务。补查只获取列表，不发消息、不自动启动应用。缓存生效时的异常记录仅保留在本机历史中，不会将工具标成故障。

## 当前安全边界

- 不监听端口，不常驻后台；
- 只允许 helper 直连编译期固定的 dev/test/prod Bus 换票 endpoint；不继承代理环境、不跟随重定向；
- Ed25519 私钥种子与设备交换授权分别保存在 non-sync、ThisDeviceOnly 的 macOS data-protection Keychain 项；
- RPC 不接受路径、命令、URL、环境变量或任意 argv；
- 只对唯一且已识别来源的候选执行固定 `--version`；
- 项目路径只通过系统 picker bookmark 进入 Bridge；Terminal trampoline 只含 helper 路径和一次性 ticket ID；
- consumer 在 `exec` 前重新校验目录、安装和 profile，并移除目标凭据、网关覆盖和动态加载器环境；
- stdio 模式 stdout 只输出 JSON-RPC frame；helper 成功时 stdout 只输出一行短期 Token，失败时为空；
- Terminal 启动只代表 L1，不把本地配置或 loopback smoke 冒充为真实网关 L3/ready。

完整协议见 [`docs/contracts/local-coding-tools-contract.md`](../../docs/contracts/local-coding-tools-contract.md)，项目启动见 [`F31 M1F-B 计划`](../../docs/features/F31-local-coding-tools-m1fb-project-launch-plan.md)，隔离实机验收见 [`F31 本地黑盒验证方案`](../../docs/features/F31-local-coding-tools-local-blackbox-validation.md)。

## macOS 发布形态

生产 Bridge 不是裸命令行文件，而是：

```text
ReadyAgent.app/Contents/Helpers/ReadyAgentLocalBridge.app/
  Contents/
    Info.plist
    embedded.provisionprofile
    MacOS/readyagent-local-bridge
```

这是因为 data-protection Keychain 的 Keychain access group 需要受 provisioning profile 授权。Debug 的 ad-hoc wrapper 只用于包结构、架构和 L0 smoke，不带该受限 entitlement，不能用于注册设备或证明 Keychain 可用。发布签名和环境变量见 [`readyagent-app README`](../readyagent-app/README.md#本地编程工具-bridge)。

## 进程入口

```text
# readyagent-app 按需拉起的 stdio JSON-RPC
readyagent-local-bridge

# Codex auth.command / Claude Code apiKeyHelper 使用
readyagent-local-bridge credential get --target codex_cli
readyagent-local-bridge credential get --target claude_cli

# 系统 Terminal trampoline 使用；不是 JSON-RPC 方法
readyagent-local-bridge launch consume --ticket <one-time-ticket-id>
```

stdio 初始化后可公布 `tool.detect`、credential、config、`project.grant.create`、`launch.plan` 与 `launch.execute` 等已实现方法；接了版本目录后还公布 `catalog.apply`（`install.plan` 随之接受 `upgrade / rollback`，`tool.detect` 多带 `available_version / rollback_version / update_available`，契约 §2.7.4；各环境信任的目录公钥在 `internal/catalog/keys.go`）。注册 HTTP 仍由已登录 readyagent-app 执行；Bridge 不接收 App access token。

## 本地验证

```bash
go fmt ./...
go vet ./...
go test ./...
go test -race ./...
go build ./...
```

普通测试不会打开 Terminal 或调用真实 Claude Code。两个隔离黑盒必须显式开启：

```bash
# 会短暂打开系统 Terminal；只使用临时 HOME、临时项目和假 CLI
READYAGENT_RUN_TERMINAL_SMOKE=1 go test ./internal/launch -run '^TestMacOSTerminalLaunchSmoke$' -count=1 -v

# 调用已安装的锁定版 Claude Code；只连接 loopback Messages stub
READYAGENT_RUN_CLAUDE_GATEWAY_SMOKE=1 go test ./internal/launch -run '^TestClaudeCodeLoopbackGatewaySmoke$' -count=1 -v
```

当前已验证 Go/cgo arm64/x86_64 构建、universal 合并、ad-hoc Hardened Runtime wrapper、Xcode Debug 内嵌、stdio initialize、真实 Terminal 启动链和真实 Claude Code `2.1.263` 的 loopback Messages 兼容。尚未在具备 helper provisioning profile 与 Developer ID identity 的发布签名机完成真实 Keychain、公证、Bus 注册或真实网关 L3，不得把 ad-hoc/loopback 结果作为生产 Bridge 分发。自动测试不会写开发者本机的真实 Keychain。
