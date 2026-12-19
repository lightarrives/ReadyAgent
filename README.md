# ReadyAgent

**装好就能用**

ReadyAgent 是一款桌面 AI 工作区，可以在「本地开发工具」安装和配置 Codex 与 Claude Code。你可以和内置数字员工「小知」聊天，把本地资料交给它整理，也可以在「技能广场」选择技能，制作 PPT 或搭建企业官网。启动后直接进入本地工作区。

[下载最新版本](https://github.com/lightarrives/ReadyAgent/releases/latest) · [安装与源码构建](docs/INSTALL.md) · [反馈问题](https://github.com/lightarrives/ReadyAgent/issues)

## 从这里开始

| 你的设备 | 最新稳定版 | 安装包 |
| --- | --- | --- |
| Apple Silicon Mac（M 系列） | ![Apple Silicon Mac（M 系列） 最新稳定版](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fdownloads.lightarrives.com%2Fchannels%2Fstable%2Farm64.json&query=%24.version&label=%E7%89%88%E6%9C%AC&color=blue) | [下载 DMG](https://lightarrives.com/api/agent-bus/v1/app/download/latest?platform=macos&arch=arm64) |
| Intel Mac | ![Intel Mac 最新稳定版](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fdownloads.lightarrives.com%2Fchannels%2Fstable%2Fx64.json&query=%24.version&label=%E7%89%88%E6%9C%AC&color=blue) | [下载 DMG](https://lightarrives.com/api/agent-bus/v1/app/download/latest?platform=macos&arch=x64) |
| Windows x64 | ![Windows x64 最新稳定版](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fdownloads.lightarrives.com%2Fchannels%2Fstable%2Fwindows.json&query=%24.version&label=%E7%89%88%E6%9C%AC&color=blue) | [下载 EXE](https://lightarrives.com/api/agent-bus/v1/app/download/latest?platform=windows) |

> **Windows 1.0.21 及更早版本的用户**，请退出 ReadyAgent，下载上表中的 EXE 并覆盖安装一次。Windows 从 1.0.22 起使用新的更新签名密钥，完成这次安装后即可继续在软件内更新。macOS 用户无需手动操作。

1. **准备本机引擎。** 进入「本地开发工具」，一键安装 Codex 或 Claude Code 的桌面端和命令行。选择官方账号登录，或使用已配置的第三方模型服务。
2. **和小知对话。** 在「对话」里直接提问。要为小知更换本地引擎，打开「数字员工 → 小知」。处理本地资料时，可以添加附件，或在输入框下方选择工作目录和访问权限。
3. **制作第一份 PPT。** 进入「技能广场」，点击卡片上的「查看示例」翻阅成品和提示词。打开「使用」菜单，选择「在 ReadyAgent 中使用」，在聊天框写下自己的主题、听众、页数和资料，然后发送。
4. **制作企业官网。** 在「技能广场」找到 `tech-site-motion`，点「查看示例」预览赤原科技官网。选「使用 → 在 ReadyAgent 中使用」，再告诉小知你的公司做什么、网站给谁看，以及希望访客完成什么操作。

点击侧栏底部的月亮按钮，可从浅底蓝色切换到深底青蓝色的夜间主题。点击太阳按钮即可切回。新建任务和数字员工弹框也会跟随当前主题。

## 对话与文件交付

可以在聊天框附上 TXT、Markdown、Word、PDF、PPT 或 Excel，让小知提取要点、对比多份资料，或把数据汇总为新的 Excel。扫描版 PDF 和图片式 PPT 需要使用支持看图的模型识别页面。

带技能的消息发送成功后，技能名称会显示在对应消息上，输入框随即清空本次选择。小知生成文件后，可直接点击回复里的下载卡片；同一份成品重复发布时只显示一张卡片。

![小知在对话中交付直播发布用的 PPTX 和逐页上屏文案，两份文件均可点击下载](docs/images/screenshots/day/chat-delivery.webp)

## 技能广场

技能广场提供企业官网和 PPT 演示技能。可以先查看成品，再选择适合自己的技能。

![技能广场中的 PPT 演示技能和 tech-site-motion 官网技能，可按场景筛选或查看示例](docs/images/screenshots/day/skill-gallery.webp)

| 想做什么 | 可以从哪个技能开始 |
| --- | --- |
| 为科技企业制作带动效的官网，展示产品、客户案例和预约演示入口 | **tech-site-motion** |
| 给投资人或客户做路演，用整页图片讲清一个观点 | **baoyu-slide-deck** |
| 在线下沙龙或品牌分享会上播放 HTML 演示 | **dashi-ppt** |
| 把工作汇报做成有明确视觉风格的 HTML 演示 | **huashu-design** |
| 沿用公司的 PPTX 模板，替换培训或例会内容 | **gorden-ppt-skill** |
| 做一份还要继续修改标题和正文的 PPTX | **ppt-master** |
| 制作适合发布会、大屏播放的图片式 PPTX | **codex-ppt** |

图片式 PPTX 每页是一张图，需要可用的生图服务。需要逐段编辑文字时，可选择可编辑 PPTX 技能，并在消息里写明要求。有现成模板时，可随消息附上模板文件。广场的「使用」菜单还提供 Codex 和 Claude Code 入口。[官方技能仓库](https://github.com/lightarrives/skills)

![白天主题下查看 baoyu-slide-deck 的内置示例：左侧是《晚安面包》12 页融资路演的成品预览，右侧是对应提示词](docs/images/screenshots/day/ppt-example.png)

**官网示例 · 赤原科技**　打开 `tech-site-motion` 的「查看示例」可翻看 15 张页面截图。要查看或修改完整工程，选择「使用 → 下载示例官网」保存 ZIP。[查看示例源码](https://github.com/lightarrives/skills/tree/main/skills/web-design/tech-site-motion/examples/redfield-tech)

![tech-site-motion 制作的赤原科技官网首页，首屏以火星地平线为背景](docs/images/screenshots/tech-site-motion-home.webp)

## 数字员工

「全部」列表的第一张卡片是小知，第二张是「定制数字员工」，可以点击「联系商务」了解团队定制。点击右上角「新建数字员工」可设置名称、主要职责和本地引擎。每位本地数字员工使用一个持续会话，手动对话和自动任务共享上下文；重启 ReadyAgent 后可以继续。自建员工从第三张卡片开始排列，也可以按名称搜索。[官方员工仓库](https://github.com/lightarrives/agents)

![数字员工页展示小知、定制数字员工和右上角的新建入口](docs/images/screenshots/day/employees.webp)

## 自动任务

在「自动任务」中新建任务，写下执行内容、选择数字员工，再设置运行时间。以整理周报为例，可以让小知按项目汇总进展、待解决问题和下周计划，并注明来源文件。保存后可暂停、立即执行或查看历史。客户端关闭期间任务暂停，重新打开后会对错过的到期任务补执行一次。

## 模型服务

「模型服务」集中管理服务商、API 地址、密钥和模型列表。员工、会话和任务记录保存在本机 SQLite；API 密钥以明文保存在应用私有配置目录。员工消息由所选 CLI 提交给它配置的模型服务。[数据位置与备份](docs/INSTALL.md#桌面本地使用默认入口)

![模型服务页展示蜂桥的 API 地址、已配置模型和获取模型列表入口](docs/images/screenshots/day/model-services.webp)

## 本地开发工具

使用 Codex 或 Claude Code 时，可以在「本地开发工具」查看安装状态和版本、选择模型服务、检查连接，并打开对应桌面端。

![本地开发工具页展示安装版本和连接状态，Claude 的模型服务菜单可切换官方账号或蜂桥](docs/images/screenshots/day/developer-tools.webp)

## 项目结构

```text
apps/
  readyagent-app/          桌面客户端（Flutter）
  readyagent-local-bridge/ 本地桥接（Go）
packages/             客户端共享业务、UI 与契约
services/
  community-runtime/  本机 CLI 与技能工具宿主（TypeScript）
third_party/         随源码保留的第三方组件
```

## 参与社区

欢迎通过 [GitHub Issues](https://github.com/lightarrives/ReadyAgent/issues)反馈问题和提出建议。提交问题时请附系统版本、复现步骤和脱敏后的日志。代码及文档贡献政策见[贡献指南](CONTRIBUTING.md)。

- [支持渠道](SUPPORT.md) · [安全漏洞私密报告](SECURITY.md)
- [行为规范](CODE_OF_CONDUCT.md) · [维护流程](GOVERNANCE.md)
- [更新记录](CHANGELOG.md) · [第三方声明](THIRD_PARTY_NOTICES.md)

## 许可与商业授权

ReadyAgent 采用标准 [GNU Affero General Public License 第 3 版（AGPL-3.0）](LICENSE)，允许遵守适用条款的商业使用。第三方组件保留各自许可与归属。

如需获得 AGPL 义务豁免，可另行协商商业授权，具体范围以双方协议为准。请访问[ReadyAgent 官网](https://lightarrives.com/)的“联系销售”入口。

版权署名：LightArrives。项目名称与标识不代表对第三方服务或衍生产品的背书。
