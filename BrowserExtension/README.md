# Chromium 额度扩展

在 Chromium 已登录 OpenAI 后，将官方 Credit grants 页的总额、剩余和到期日传给本机 Codex 用量 App。不会把浏览器登录信息传给 App，也不需要在 App 内再登录。

## 首次安装

1. 更新用量 App 至 1.3.19，确认包含本机连接程序。
2. 在 Chromium 的 `chrome://extensions` 打开开发者模式，点击“加载已解压的扩展程序”，选择本目录中的 `OpenAICredits` 文件夹。
3. 扩展 ID 应为 `jlmjlmkimklglhgbhgnjobfcljgdldpb`。扩展权限限定为 OpenAI 平台的站点访问、本机消息、设置存储和定时器；代码仅在 `/settings/organization/billing/credit-grants` 路径读取可见文字。
4. 经用户确认安装后运行 `Scripts/install-credit-bridge.py`，登记只允许该扩展的本机连接。
5. 点击扩展中的“同步当前组织至用量 App”，核对返回的组织、金额与日期。App 会自动接收新的本机记录。

“每 30 分钟自动更新”默认关闭。先手动同步一次确认组织后才能开启；浏览器需运行，可能短暂打开后台账单页。自动任务只关闭自己创建且用户没有激活的标签页。登录失效、页面格式变化、分页或组织变化时保留上次记录，不显示虚假的新余额。

## 权限与数据

扩展不申请 cookies、debugger、webRequest、历史记录或访问所有网站的权限。仅读取英文额度表和组织名称，通过 Chromium Native Messaging 传给本机固定程序；消息大小和来源受到校验，程序不具备读取 Admin Key 的功能。原始账单文本不保存，不上传到第三方。App 仍独立用 Admin Key 查询 Token 和费用，之前的 WebKit 登录与自动抓取不恢复。

卸载扩展会停止浏览器端更新；现有额度记录保留。暂停更新只需取消扩展内自动更新选项。
