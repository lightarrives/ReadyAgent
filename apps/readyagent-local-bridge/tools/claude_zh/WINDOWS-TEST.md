# Windows 复测提示词

在 ReadyAgent 仓库根目录拉取最新 main，在独立工作树测试。每步成功后再继续。

~~~powershell
git fetch origin main
git worktree add --detach ..\readyagent-zh-test origin/main
Set-Location ..\readyagent-zh-test
git rev-parse HEAD
Set-Location apps\readyagent-local-bridge
go mod vendor
go test -count=1 -v ./internal/install -run '^TestZH'
go test ./...
Set-Location tools\claude_zh
python -m unittest discover
~~~

请先看 TestZHWindowsLaunchCache 的结果。它用临时文件和验签计数器，在 Windows 上不需要真实证书就能验证完整校验次数。它不代替真实签名包的启动测试。

请在 Windows 11 x64 的独立测试用户或可回滚虚拟机上，实测 ReadyAgent 的 Claude 中文完整离线组件。只做本地构建和测试，不提交、推送、发版或上传文件。保留现有工作树、官方包、原始配置和凭证，不给 Claude 增加权限。

1. 先确认代码包含 apps/readyagent-local-bridge/tools/claude_zh。记录 Windows 版本、CPU、Git 提交、原版 Claude 和 ReadyAgent 版本，确认原版签名、包注册和 CoworkVMService 状态。
2. 按照同目录 README.md 的 Windows 部分，用已注册的官方完整离线 MSIX、同架构 Electron 和受信 Authenticode 证书生成 ZIP。没有证书或完整包时报告具体缺项，继续做可执行的编译和单测。不要绕过签名、导出密钥、改 WindowsApps 权限或使用在线安装器代替。
3. 在测试工作树运行 python lock.py "$env:STAGE" --preload，再重新构建 Bridge 和 ReadyAgent。确认实际运行的 Bridge 已包含 windows/x64 版本锁，识别到 claude_zh_offline 组件。空锁只会走官方流程，不能算汉化验收通过。
4. 分别测全新安装、已有官方版补齐和旧汉化版升级。确认只显示一行 Claude，重启后不重复下载，原版签名和服务注册保持正常。切到蜂桥后从 ReadyAgent 打开，核对进程实际路径为受管目录下 app/ClaudeZH.exe，检查欢迎页、侧栏、设置和菜单。切回官方应启动原版。测试蜂桥到另一家再切回，检查历史记录、模型列表、CLI 和配置恢复。确认第三方受管配置关闭了桌面端自更新。
5. 在隔离网络下只放行已授权的蜂桥地址，使用全新用户目录，不复用宿主或虚拟机缓存。观察首次打开是否另下组件。用测试账号发送一次“仅回复 34”，在 Cowork 创建一个临时文本文件并核对内容。记录启动耗时、拦截域名和具体报错。若没有允许计费的测试账号，明确标为未测。
6. 再测运行中升级、断网、下载中断、错误摘要、篡改 ASAR、签名异常及原版高于锁定版本。应阻止不可信组件启动，升级失败保留旧文件，不能降级原版。报告每项通过、失败或未测，附脱敏截图、进程路径、错误码和日志摘要。不要发送 API Key、Cookie、个人目录名或凭证文件。

## 重点复测启动速度

在启动测试版 ReadyAgent 的同一个 PowerShell 窗口设置以下临时变量。先完全退出已运行的 ReadyAgent，让新进程继承该变量。测试后退出测试版并清除变量。

~~~powershell
$env:READYAGENT_BRIDGE_DEBUG_LOG = Join-Path $env:TEMP ("zh-check-" + [guid]::NewGuid() + ".log")
# 从当前窗口启动测试版并完成以下操作，再查看校验耗时
Select-String -Path $env:READYAGENT_BRIDGE_DEBUG_LOG -Pattern 'claude-zh check='
Remove-Item Env:READYAGENT_BRIDGE_DEBUG_LOG
~~~

- 用 NTFS 目录。安装和升级应出现 check=full install=true ok=true。完全退出 Claude 后从 ReadyAgent 连续打开三次，期间重启一次 ReadyAgent。未改动的安装应为 check=quick install=false ok=true。确认不再对 ClaudeZH.exe 重跑 Authenticode，也不重读 Cowork 镜像内容。
- 分别记录校验日志的 elapsed_ms、点击到进程出现、窗口出现和可输入的耗时。校验耗时不包含模型列表、官方包检测和应用自身启动。只回传以上校验行及耗时，不发送完整调试日志。
- 在可恢复的测试副本中，退出后移走 current/.verified-v1，首次重开应为 full，第二次为 quick。另做同长度修改 app.asar 并还原修改时间、替换 EXE、增加 DLL、修改 inventory.json 的反例，均应拒绝启动。每项之间还原测试快照，不改官方安装。
