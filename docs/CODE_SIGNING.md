# Code signing policy

本政策适用于 [ReadyAgent 社区版](https://github.com/lightarrives/ReadyAgent) 的 Windows x64 安装包。最近更新于 2026 年 12 月 25 日。

## 如何核对下载文件

1. 从[正式发布页](https://github.com/lightarrives/ReadyAgent/releases/latest)下载对应版本的 EXE。用 PowerShell 的 `Get-FileHash -Algorithm SHA256 -LiteralPath '安装包路径'` 计算摘要，与该版本 Windows 安装包的 SHA-256 对照。
2. 在文件属性的「数字签名」中检查签名状态和发布者，并与该版本的发布说明核对。如果摘要不符、签名无效或发布者与说明不符，请停止安装并[私下报告](../SECURITY.md)。

现有 Windows 自动更新使用 Ed25519 校验安装包。Windows 用于显示发布者的 Authenticode 签名是另一项检查。1.0.22 的更新清单已有更新签名，安装包尚未由 SignPath Foundation 签名。

## Windows 签名范围与署名

ReadyAgent 已通过 SignPath Foundation 开源项目资格审核。以下署名仅适用于使用正式证书完成签名并在发布说明中明确标注的安装包。

> Free code signing provided by [SignPath.io](https://about.signpath.io), certificate by [SignPath Foundation](https://signpath.org)

申请范围限于 ReadyAgent 团队从公开源码构建的 Windows 安装程序。第三方运行库、工具安装包以及用户生成的文件不单独送签。第三方组件保留各自的许可证及原有签名。macOS 版本的签名与公证另见各版本发布说明。

## 团队职责

按[项目治理规则](../GOVERNANCE.md)和[仓库权限组](https://github.com/lightarrives/ReadyAgent/settings/access)划分职责。权限名单可能仅对管理员可见。

| 角色 | 成员与责任 |
| --- | --- |
| Authors | 仓库中获准直接提交代码的维护者，负责源码和构建脚本。 |
| Reviewers | 有审核和合并权限的维护者，逐项审核其他贡献者的修改，包括构建和发布流程的变更。 |
| Approvers | 由维护团队从仓库管理员中指定并加入 SignPath 审批组的发布负责人，逐次人工批准或拒绝签名请求。 |

启用基金会签名前，团队须确认审批组成员，并为所有参与成员的 GitHub 和 SignPath 账号启用多因素认证。未完成上述检查不得发起正式签名。

## GitHub Actions 接入

签名环境 `windows-release` 只允许 `main` 分支使用。为 `lightarrives/ReadyAgent` 安装 SignPath GitHub App，将 CI builds 用户的提交令牌单独存入环境密钥 `SIGNPATH_API_TOKEN`，保留原有的 `WINDOWS_UPDATE_PRIVATE_KEY`。

SignPath 项目 `ReadyAgent` 只签 ZIP 根目录下的 `ReadyAgent_${version}_windows_x64.exe`。参数 `version` 是去掉前缀 v 的版本号。Inno Setup 会在 PE 元数据末尾填充空格，SignPath 会逐字匹配，但会去除传入参数末尾的空格。请在 XML 中为产品名 `ReadyAgent` 补 50 个空格，在产品版本 `${version}` 后补上 50 减去版本号长度的空格。

例如 `1.0.24` 长度为 6，工作流选用 `windows-x64-installer`，XML 补 44 个空格。其他长度 N 使用 `windows-x64-installer-vN`，配置不存在时签名会失败。升级打包工具或首次采用新长度前，请用测试签名复核配置。

- **测试签名**　在 Windows x64 installer 工作流选择 `main` 和已有的稳定版本标签，勾选 `test_signing`，保持 `publish` 关闭。工作流使用 `test-signing`，只在 GitHub 临时运行器中校验指定的自签名证书。测试签名结果不上传、不发布，不要在用户电脑上安装测试证书。
- **等待正式证书**　环境变量 `SIGNPATH_MODE=pending` 且未配置正式证书指纹时，正式发布沿用原有的 Ed25519 更新签名。该期间的安装包没有基金会签名。
- **启用正式签名**　完成基金会复核、审批组及多因素认证检查后，将正式证书的 SHA-256 指纹（64 位十六进制，无分隔符）填入环境变量 `SIGNPATH_RELEASE_SHA256`，再设置 `SIGNPATH_MODE=production`。此后每次发布自动向 `release-signing` 提交请求，等待人工批准。签名失败、超时、指纹不符或缺少时间戳都会停止发布。凭证和证书变更须同步核对签名策略。

## 发布与异常处理

1. 在[公开的 GitHub Actions 工作流](https://github.com/lightarrives/ReadyAgent/actions/workflows/windows-installer.yml)中从可追溯的源码提交构建。审核版本、构建记录、依赖来源和安装包内容。不得用本机替换的文件送签。
2. 获批接入后，签名配置须限定产品名为 ReadyAgent，确保同一构建的送签文件产品版本一致。每次发布均需审批人核对来源和元数据，人工确认后才可签名。
3. 校验最终安装包的发布者和签名，再基于同一份文件计算 SHA-256、生成 Ed25519 更新签名和更新清单。在发布页注明版本、源码提交与实际签名状态。
4. 发现异常时暂停相关签名与分发，核对构建及审批记录，配合签名服务调查，必要时请求撤销签名并发布修复版本。

[隐私政策 / Privacy policy](PRIVACY.md) · [SignPath Foundation 项目条件](https://signpath.org/terms) · [安全反馈](../SECURITY.md)
