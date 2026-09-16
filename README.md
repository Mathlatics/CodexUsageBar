# Codex Usage Bar

一个原生 macOS 菜单栏应用，用来显示当前 ChatGPT/Codex 订阅的额度使用情况。

它直接启动官方 `codex app-server`，通过本地 JSONL 协议调用：

- `account/rateLimits/read`：各额度桶、已用百分比、窗口长度、重置时间；
- `account/rateLimits/updated`：额度变化通知；
- `account/usage/read`：每日和累计 token 活动。

应用复用 Codex 自己的登录状态，不读取 `~/.codex/auth.json`，不保存 token，也不需要额外填写 API Key。

## 系统要求

- macOS 13 或更高版本；
- 已安装 Codex CLI 或 ChatGPT/Codex 桌面应用；
- Codex 已使用 ChatGPT 账号登录。

可以先在终端确认：

```bash
codex --version
codex login status
```

仅使用 API Key 登录时，官方的 ChatGPT token 活动接口不可用；它和 OpenAI API Platform 的组织用量不是同一套数据。

## 构建与运行

不需要完整 Xcode，只要 Apple Command Line Tools 和 Swift：

```bash
git clone https://github.com/Mathlatics/CodexUsageBar.git
cd CodexUsageBar
./Scripts/install-local.sh
```

安装脚本会先构建 `build/CodexUsageBar.zip`，再安装到 `~/Applications`。之所以先在系统临时目录签名再打包，是因为 iCloud/File Provider 管理的 `Documents` 目录会自动给 `.app` 文件夹附加 Finder 扩展属性，直接在工作区签名会被 macOS 判定为无效。

只构建签名归档、不安装：

```bash
./Scripts/build-app.sh
```

以后仅启动已安装版本：

```bash
open ~/Applications/CodexUsageBar.app
```

模型与协议兼容性自检：

```bash
./Scripts/test.sh
```

当前 Apple Command Line Tools 发行包不附带 `XCTest`/`Testing` 模块，因此自检使用一个无第三方依赖的 Swift 可执行目标；完整 Xcode 不是构建或验证本应用的前提。

若要同时连接当前 Codex 登录做实时协议烟测：

```bash
./Scripts/test.sh --live
```

## 使用方式

顶栏默认显示主 Codex 额度窗口的“剩余百分比”，例如 `Codex 70%`。点击后可查看：

- 5 小时和 7 天等额度窗口；
- 动态返回的其他模型/额度桶；
- 每个窗口的剩余额度、更新时间和重置时间；
- 最近日、最近 7 个活跃日及累计 token 活动；
- 可用额度重置次数；
- 当前使用的 Codex 可执行文件与 App Server 版本。

应用常驻一个本地 App Server 子进程，每 2 分钟读取一次完整快照，并在收到稀疏额度更新通知时重新读取。断线会指数退避重连；读取失败时保留最后一次成功数据。

## 数据源边界

这是 OpenAI 官方公开的 Codex App Server 协议，但当前仍标记为 **Experimental**，官方说明它可能随 CLI 版本变化。应用因此采用宽松 JSON 解码、动态额度桶、缺失字段容错和自动重连，但升级 Codex 后仍可能需要同步调整。

官方资料：

- [Codex App Server](https://developers.openai.com/codex/app-server)
- [OpenAI API Usage（仅 API 组织，不是 ChatGPT/Codex 订阅额度）](https://developers.openai.com/api/reference/resources/admin/subresources/organization/subresources/usage)

## 项目结构

```text
Sources/CodexUsageCore/  App Server 客户端、路径检测与数据模型
Sources/CodexUsageBar/   SwiftUI 菜单栏界面与刷新状态
Support/Info.plist       LSUIElement 菜单栏应用配置
Scripts/                 构建、签名和本机安装脚本
Tests/                   无 XCTest 依赖的协议模型自检
```

本机构建使用 ad-hoc 签名。若要分发给其他人，需要 Apple Developer ID 签名与 notarization。

## 本机 CPA Keeper 调用面板

Keeper 标题右侧的滑杆按钮打开“定制显示”。所有选择立即生效并保存，重启后保留；“恢复默认”还原初始布局。

- 卡片列数：1、2 或 3 列。
- 区域顺序：统计在前或最近调用在前。
- 调用布局：4 项以内使用带表头的对齐表格，超过 4 项自动使用多行详情。
- 指标及字段：勾选显示，通过上下箭头调整顺序。
- 统计指标：调用数、成功率、Token 总量、平均耗时、平均首字延迟。
- 调用字段：API 名称、模型、耗时、首字延迟、总 Token、时间、输入 Token、输出 Token、缓存 Token、推理 Token、推理强度、服务等级；成功或失败状态始终保留。
- “最近调用”右侧的“显示字段”可直接勾选、排序，提供简洁、性能、Token 明细三个快捷组合；超过 4 项自动分行。新增字段不会自动改变已有选择。缺失数据显示横线，服务等级优先使用响应值。
- 统计时段：今日、近 24 小时、近 7 天。
- 最近调用：隐藏、3 条、5 条、10 条，使用同一统计时段。

调用数据只读自 `~/.local/var/cpa-usage-keeper/app.db`，不显示或导出密钥及调用内容，也不修改数据库。今日按 Mac 当前时区的自然日统计，另外两个时段从当前时间向前滚动。成功率为成功记录数除以全部记录数，无调用时显示横线；平均耗时和首字延迟只包含成功且相应计时大于零的记录。统计覆盖该 Keeper 保存的全部调用。

每 2 分钟、手动刷新及每次打开弹出框时刷新 Keeper 数据。切换时段或条数也会重新读取；修改布局或顺序无需额外查询。读取失败保留同一统计范围的上次数据并标记错误；可点击“详情”打开本机 Keeper。

弹出框按内容自动调整高度，只有超出当前屏幕可用高度时才启用滚动，展开定制设置也使用同一规则。

API 名称取自 Keeper 的 API 密钥别名；未设置别名显示“未命名 API”，没有对应记录时显示“未知 API”。原始密钥不会作为显示名称。

“全部模型／模型筛选”支持多选，同时影响统计卡片和最近调用，选择会自动保存。清除筛选恢复全部模型；全不选显示零条记录，仍保留模型列表以便重新选择。新模型在“全部模型”状态下自动纳入，明确多选时只显示已选模型。

## 许可证

项目源码采用 [MIT License](LICENSE)。这是独立开发的非官方工具，与 OpenAI 无隶属或背书关系。OpenAI、Codex 名称及标识的相关权利归各自权利人所有，不包含在本项目的 MIT 授权中。
