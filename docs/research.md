# macOS 磁盘清理类产品调研（面向 SwiftUI 磁盘清理 App 的规则与功能选型）

> 调研日期：2026-12-10　|　调研环境：macOS 27.0.1（Darwin 27）　|　范围：**只看与“释放磁盘空间”相关的功能**（不含杀毒、内存加速、隐私清理、启动项管理、App 更新器）。
>
> 开源项目均基于当日拉取的源码逐行核对（不贴源码，只提炼路径与规则事实）；闭源产品以官网帮助文档 / 发布说明 / GitHub README 为准，营销描述一律忽略。文中 `~` = 当前用户 Home；`<uid>`、`<hash>`、`<wxid>` 等为占位符。

## 0. 结论速览

1. **三个开源项目各有所长**：
   - **Lemon**：功能面最贴近国内用户（微信专项、微信/企业微信/QQ“文件搬家”、重复文件、相似照片、大文件、Treemap、卸载）。但宣传的“上百款软件定制规则”由服务端下发、**从未开源**（开源仓库当前代码已改为只用内置规则，并会删除未签名的下载规则文件）；开源内置规则只有 18 个条目、47 条路径（外加 86 条过滤器）。
   - **Pearcleaner**：卸载和孤儿检测最强，全部进废纸篓且可撤销。但匹配偏宽，残留默认全选；开发环境列表不分级（缓存、安装目录、配置混在一起）；项目已停更。
   - **Mole**：规则最全、安全工程最重（三态探测、SQLite 族、运行守卫、保护名单、白名单、身份复核、预览/执行一致）。是我们规则库和守卫逻辑的最佳参考。注意它的 `clean` 是永久删除且没有勾选界面。
2. **商业产品**：
   - **CleanMyMac** 的“Smart Selection”默认策略最成熟：保留最新一份；Gradle、模块缓存、Archives 不自动选；My Clutter 永不自动选。
   - **DaisyDisk** 在可视化、快照和可清除空间的呈现上最好。
   - 没有任何闭源产品做国内 IM 专项。“自动更新器残留”和“开发者包管理器缓存”几乎没人做（只有 2026 年新出的 CleanMyMac CLI）。
3. **实测样例（一台开发用 Mac）**：最大可回收项是：
   - **飞书 / Lark 约 51GB**：内嵌 Chromium 的 CacheStorage 约 31GB、日志 3.9GB、HTTP 缓存 4.4GB；
   - 微信容器 11GB，另有 Sparkle 更新残留 1.9GB；
   - 开发者目录：AVD 18.5GB、Docker 15.5GB、rustup 8GB。

   → 国内 IM 与 Electron 客户端的安全子集、更新器残留、开发者缓存是最有价值的差异化方向。
4. **最大的坑**：
   - 删语言文件 / 瘦身二进制会破坏签名或更新：Lemon 曾导致大量 App “已损坏”，现已移除该功能。
   - 删除运行中 App 的缓存，或 SQLite 的 `-wal`，会损坏数据。
   - iCloud dataless 文件：删除几乎不释放本地空间，却会从所有设备删除。
   - APFS 克隆和快照会让“已释放”被严重夸大。
   - 把 purgeable 算作可用空间。
   - 名为 Caches 的目录里可能是用户文件（QQ、企业微信、Podcasts、Spotify）。
   - 微信媒体在服务器只保留 120 小时，本机常是唯一副本。
   - POP 邮件附件删了无法找回。
5. **系统层面的新变化（已核对 Apple 发布说明）**：
   - macOS 27 起，访问其他开发团队的 App 容器 / App Group 容器**默认拒绝且不再弹窗**。
   - App 不能再直接读 TCC 数据库。
   - macOS 27.3 的 FDA 授权改为鼓励“只授予特定文件夹”。

   → 权限检测必须按路径进行，不能再用一个“是否有 FDA”的总开关。
6. **建议**：
   - 规则分四级：A 默认勾选、B 列出不选、C 只展示并引导、X 永不删。
   - 纯缓存直接删除；用户数据进废纸篓并留操作历史。
   - 大小按分配块计算，并识别克隆。
   - “已释放”按清理前后的可用空间差计算。
   - 默认不做语言文件和二进制瘦身。
   - 快照、purgeable、“系统数据”只展示和解释。
   - 闭源产品不要直接复制 GPL 代码或规则文件。

---

## 1. 调研对象、版本与方法

版本信息于 2026-12-10 通过厂商更新日志、Sparkle appcast、GitHub API、Homebrew cask API、iTunes Lookup API 核对：

| 产品 | 最新版本（日期） | 形态 / 价格 | 来源 |
|---|---|---|---|
| 腾讯柠檬清理 | 官网完整版 **5.3.10**（2026-11-26）；App Store「柠檬清理 Lite」**4.2.13**（2026-07-07）；开源仓库 release **v5.1.20**（2025-10-22，开源版落后于官网版） | 免费 | https://lemon.qq.com/ ・ https://apps.apple.com/cn/app/id1449962996 ・ https://github.com/Tencent/lemon-cleaner/releases |
| CleanMyMac（MacPaw，2024 年由 CleanMyMac X 更名） | **5.7.5**（MAS 2026-12-08；官网 changelog 列到 5.7.4 / 2026-11-06） | 订阅或买断，有试用；MAS 版功能缩水；也在 Setapp | https://macpaw.com/cleanmymac/whats-new ・ https://apps.apple.com/us/app/cleanmymac-by-macpaw/id1339170533 |
| CleanMyMac CLI（MacPaw 新出） | **v1.0.0 Public Beta**（2026-07-17） | `brew install --cask cleanmymac-cli`，专有许可 | https://github.com/MacPaw/cleanmymac-cli |
| BuhoCleaner（Dr.Buho） | **1.17.1**（2026-11-12） | 年费 / 买断，不上 MAS | https://www.drbuho.com/buhocleaner/download |
| DaisyDisk | 直销 **4.34.2**（2026-07-10）；MAS **4.34.3**（2026-10-12） | $9.99 买断 | https://daisydiskapp.com/releases |
| GrandPerspective | **3.8.2**（2026-12-06，SourceForge）；MAS 3.8.1 | 免费（MAS $2.99） | https://grandperspectiv.sourceforge.net/ |
| OmniDiskSweeper | **1.16**（2025-09-12） | 免费 | https://www.omnigroup.com/more |
| AppCleaner（FreeMacSoft） | **3.7**（2026-09-22，需 macOS 15.6+） | 免费 | https://freemacsoft.net/appcleaner/releasenotes.html |
| App Cleaner & Uninstaller（Nektony） | **10.0.4**（2026-12-04） | 免费版只能查看；Pro $14.95/年 | https://nektony.com/help/app-cleaner |
| DevCleaner for Xcode | **2.8.0**（2025-11-11） | 免费，GPL-3.0 | https://github.com/vashpan/xcode-dev-cleaner |
| npkill | **1.0.0**（2026-11-12，2024 年后首个版本） | MIT | https://github.com/voidcosmos/npkill |
| kondo | **v0.9**（2026-01-23） | MIT | https://github.com/tbillington/kondo |
| OnyX | **5.1.3**（macOS 27 版，仅 Apple 芯片，2026-12-03） | 免费；每个 macOS 版本一个构建 | https://www.titanium-software.fr/en/onyx.html |
| Cleaner One Pro（趋势科技） | **6.6.9**（2026-11-16，MAS） | 内购订阅 | https://apps.apple.com/us/app/cleaner-one-pro-uninstaller/id1133028347 |
| Pearcleaner | **5.4.3**（2025-11-26）；README 标注 **On Hold** | 免费（Apache-2.0 + Commons Clause） | https://github.com/alienator88/Pearcleaner |
| Mole | CLI **V1.76.0**（2026-12-05）；另有独立原生 Mole App v1.25.0（$19 买断） | CLI 免费（GPL-3.0） | https://github.com/tw93/Mole ・ https://mole.fit/ |

开源代码基线（本文所有“源码事实”均出自以下 commit）：

| 项目 | 仓库 | 分析所用 commit | 备注 |
|---|---|---|---|
| 腾讯柠檬清理 Lemon Cleaner | https://github.com/Tencent/lemon-cleaner | `2ed3d04`（2026-11-19，PR #158） | 最新 release v5.1.20（2025-10-22）；GPLv3（LemonDaemon 为 GPLv2） |
| Pearcleaner | https://github.com/alienator88/Pearcleaner | `7724df7`（2026-06-22） | Apache 2.0 + Commons Clause |
| Mole（CLI `mo`） | https://github.com/tw93/Mole | `729d13c`（2026-12-10） | SECURITY_AUDIT.md 标注 V1.76.0（2026-12-05）；GPLv3 |

---

## 2. 功能矩阵

图例：**Y**=有；**P**=部分；**N**=无；**–**=未见文档（按无处理）。列缩写：Lemon=腾讯柠檬清理（完整版）；CMM=CleanMyMac 5.7；Buho=BuhoCleaner；Daisy=DaisyDisk；GP=GrandPerspective；ODS=OmniDiskSweeper；Pear=Pearcleaner；AppCl=AppCleaner（FreeMacSoft）；Nek=Nektony App Cleaner & Uninstaller；DevCl=DevCleaner for Xcode；C1P=Cleaner One Pro。

| 功能 | Lemon | CMM | Buho | Daisy | GP | ODS | Pear | AppCl | Nek | Mole | DevCl | npkill | kondo | OnyX | C1P |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 系统垃圾（缓存/日志/临时） | Y | Y（12 组） | Y | N | N | N | N | N | P（重置 App） | Y（最全） | N | N | N | Y | Y |
| 浏览器缓存 | Y（6 款，Chrome 仅 Default） | Y（清理时退出浏览器） | Y | N | N | N | N | N | N | Y（15+ 款） | N | N | N | Y | Y |
| Xcode / 开发者垃圾 | P（仅 Xcode） | Y（+AI Clutter） | P（仅 Xcode） | N | N | N | Y（开发环境页，未分级） | N | N | Y（Xcode+30 余种包管理器/Docker/AI 工具） | Y（6 类） | P | P | – | – |
| 大文件与旧文件 | Y（≥50MB，按访问时间） | Y（≥50MB） | Y（≥50MB） | P（可视化） | P（可视化） | P（排序） | P（文件搜索） | N | N | P（Top 文件、旧下载提示） | N | N | N | N | Y（≥10MB） |
| 重复文件 | Y（自动选择） | Y（>100KB，不自动选） | Y（Smart Select） | N | N | N | N | N | N | N | N | N | N | N | Y |
| 相似照片 | Y | Y（绿点标建议保留） | Y | N | N | N | N | N | N | N | N | N | N | N | Y（+模糊/截图） |
| App 卸载 + 残留 | Y | Y | Y（100+ 定制规则） | N | N | N | Y | Y | Y | Y | N | N | N | Y（5.1 新增） | Y |
| 已删除 App 的孤儿残留 | Y | Y | Y | N | N | N | Y（默认不选） | P（仅拖入废纸篓时） | Y（Remains） | Y（30 天+多重证据） | N | N | N | – | Y |
| 磁盘空间可视化 | Y（Treemap） | Y（气泡） | Y（列表+Treemap） | Y（旭日图） | Y（Treemap） | P（分栏列表） | N | N | N | Y（TUI） | N | P（TUI 列表） | N | N | Y（Disk Map） |
| TM 本地快照 / 可清除空间 | N | Y（非 MAS） | P（可清除） | Y（非 MAS） | N | N | N | N | N | P（只报告） | N | N | N | – | – |
| 邮件附件 | Y（不选） | Y | – | N | N | N | N | N | N | Y（未修改副本 >30 天） | N | N | N | – | P |
| iOS 备份 / IPSW | Y（备份不选、IPSW 默认） | P（备份，保留最新） | – | N | N | N | N | N | N | P（IPSW 默认、备份提示） | N | N | N | – | P |
| 废纸篓 | Y（不选） | Y（含外接盘、邮件） | Y | N | N | N | N | N | N | Y（默认、永久） | N | N | N | – | P |
| 安装包（dmg/pkg） | P（dmg） | Y | P（未用 DMG） | N | N | N | P（pkg 回执） | P | Y | Y（不预选） | N | N | N | N | P |
| 微信/QQ 等 IM 专项 | **Y（微信专项 + 微信/企业微信/QQ 文件搬家）** | P（仅 Slack 下载） | N | N | N | N | N | N | N | P（仅日志与内嵌浏览器缓存：微信/企业微信/QQ/飞书/钉钉等） | N | N | N | N | N |
| 项目构建产物（node_modules 等） | N | P（仅 CMM CLI） | N | N | N | N | N | N | N | Y（mo purge） | N | Y（20 个 profile） | Y（23 类项目） | N | N |
| 语言文件 | Y（**默认勾选**） | Y（非 MAS） | – | N | N | N | Y（手动） | N | N | N | N | N | N | – | – |
| 通用二进制瘦身 | P（因事故已移除） | Y（不自动选，非 MAS） | N | N | N | N | Y（原地覆盖） | N | N | Y（暂存验证） | N | N | N | N | N |
| 云盘本地副本 | N | Y（可只删本地） | N | Y（远程扫描） | N | N | N | N | N | N（保护） | N | N | N | N | P |
| 包管理器 / Docker / Homebrew 缓存 | N | P（仅 CLI） | N | N | N | N | P（Homebrew 维护） | N | N | Y | N | N | N | N | N |
| 自动更新器残留（Sparkle/ShipIt 等） | N | – | – | N | N | N | P（作为残留位置） | N | N | P（仅个别 App） | N | N | N | N | N |

主要来源：CMM https://macpaw.com/support/cleanmymac/knowledgebase/ ；Buho https://www.drbuho.com/buhocleaner/guide/ ；Daisy https://daisydiskapp.com/guide/4/en/ ；GP https://grandperspectiv.sourceforge.net/HelpDocumentation/NavigatingViews.html ；ODS https://www.omnigroup.com/more ；AppCl https://freemacsoft.net/appcleaner/releasenotes.html ；Nek https://nektony.com/help/app-cleaner ；DevCl https://github.com/vashpan/xcode-dev-cleaner ；npkill https://github.com/voidcosmos/npkill/blob/main/docs/profiles.md ；kondo https://github.com/tbillington/kondo/blob/master/kondo-lib/src/lib.rs ；OnyX https://www.titanium-software.fr/en/onyx_release.html ；C1P https://helpcenter.trendlife.com/en-us/article/tmka-11668 ；Lemon/Pear/Mole 见第 4 章源码链接。BuhoCleaner 的 iOS 备份、邮件附件、语言文件只在无法访问的第三方页面出现，官方指南未提及，标为“–”。

---

## 3. 闭源 / 商业产品要点（只列对实现有用的事实）

### 3.1 CleanMyMac 5.x（MacPaw）

- **模块**（2026-12 知识库）：Smart Care；Cleanup（System Junk、AI Clutter、Mail Attachments、Trash Bins）；Applications（Uninstaller、Updater、Leftovers → Leftover Files / Installers）；My Clutter（Large & Old、Duplicates、Similar Images、Downloads）；Space Lens；Cloud Cleanup；My Tools；Email Cleanup（Gmail）；Browser Care（Chrome 扩展）。https://macpaw.com/support/cleanmymac/knowledgebase/missing-features
- **2025–26 变化**：5.0.5 加入“释放可清除空间（Free Up Purgeable Space）”维护任务；5.1.0 Space Lens 回归；5.2.1 Cloud Cleanup（iCloud Drive / Google Drive / OneDrive，5.3.0 加 Dropbox）；5.2.6 “Smart Insights”（macOS 26+ 用 Apple Intelligence 解释陌生项目）；5.5.5 Applications 模块后台扫描；路线图写着 “Smarter cleanup for AI agents”。已上线 **AI Clutter**：Claude / Codex / Gemini / Cursor 的缓存、日志、临时文件 + Ollama、LM Studio 本地模型（比较版本、判断本机能否运行）。https://macpaw.com/cleanmymac/whats-new ・ https://macpaw.com/support/cleanmymac/knowledgebase/ai-clutter
- **System Junk 12 组**：Broken Login Items、Broken Preferences（仅损坏的 plist）、Deleted Users（`/Users` 下遗留的已删用户 Home DMG）、Document Versions、iOS Device Backups、Language Files、System Cache Files、System Log Files、Universal Binaries（“App 更新后被删掉的架构会回来”）、User Cache Files（按 App 分组）、User Log Files、Xcode Junk（DerivedData、模块缓存、Device Support、iOS 设备日志、Archives、模拟器；只有装了 Xcode 且编过 App 才显示）。CleanMyMac X 时代的 Old Updates、Unused Disk Images、Downloads、macOS Localizations 已移除；安装包挪到 Applications › Leftovers › Installers，下载挪到 My Clutter。https://macpaw.com/support/cleanmymac/knowledgebase/system-junk-cleanup-list
- **Smart Selection 默认勾选规则**（最值得抄的默认策略）：Broken Login Items、Broken Preferences、用户/系统日志、系统缓存、语言文件**全选**；iOS 备份**除最新一个外**全选；Document Versions 只选“彼此间隔 <4 小时的版本、每段保留最新”，**最早与最新版本永不提供删除**；用户缓存**除 Gradle 缓存外**全选；Xcode Junk **除模块缓存和 Archives 外**全选；Universal Binaries 与 Deleted Users 不自动选；邮件附件**除用户修改过的附件外**全选；废纸篓全选；**My Clutter 永不自动勾选**。https://macpaw.com/support/cleanmymac/knowledgebase/system-junk
- **清理 UI**：每个分类卡片有 Review / Clean（Clean 不经审阅直接删）；Clean Up 只删当前打开的分类；右键：选择、在 Finder 显示、简介、加入忽略列表、Quick Look。Trash Bins 覆盖启动盘废纸篓、外接盘废纸篓、本地邮件废纸篓。
- **My Clutter**：先选位置；Large & Old ≥50MB，可按类型/大小/访问日期分组；Duplicates >100KB，选择菜单 Smartly / Oldest / Newest（可按组应用）；Similar Images >100KB，选择 Smartly / Oldest / Newest / Smallest / Largest，**绿点标记建议保留的那张**；Downloads 按保存来源 App（Chrome/Safari/Slack）分组。**删除是永久删除（绕过废纸篓）**，照片图库内项目进“最近删除”。“Smartly”保留哪份未公开；同门的 Gemini 2 公开规则是：自动选中 Downloads 和 Desktop 里的副本、不选 Documents 里的、永远保留原件、会从用户选择中学习规则、删除进废纸篓。https://macpaw.com/support/cleanmymac/knowledgebase/duplicate-files ・ https://macpaw.com/support/gemini/knowledgebase/gemini-2-smart-selection
- **Space Lens**：扫描磁盘或文件夹；左侧按大小排序列表 + 右侧**气泡图**（气泡越大越占空间），只画最大的若干项、其余归入 “Other items”；悬停在列表与气泡间联动高亮；点击气泡下钻、前进后退按钮、面包屑、双击空白返回上级；底部容量条显示 已用 / 可用 / 可清除（Purgeable）/ 已选；**系统项不可选**；删除经 “Review and Remove” 确认表。https://macpaw.com/support/cleanmymac/knowledgebase/space-lens-results
- **Cloud Cleanup**：同样的气泡图展示云盘文件；“Review & Remove” 删云端，“Review & Unsync” 只删本地副本；iCloud Drive 必须已在本机登录。
- **维护任务**（MAS 版没有）：刷新 DNS、**释放可清除空间**、重建 Spotlight 索引、修复磁盘权限、周期脚本（macOS 13 及更早）、加速 Mail、释放内存（仅 Intel）、**瘦身 Time Machine 本地快照**（仅配置了 TM 时）。https://macpaw.com/support/cleanmymac/knowledgebase/maintenance-tasks
- **卸载器**：分组 All / Unused（6 个月未打开）/ Suspicious / Selected / Stores / Vendors / Plugins；默认忽略系统 App；后台 Health Monitor 在用户把 App 拖进废纸篓时建议完整卸载。https://macpaw.com/support/cleanmymac/knowledgebase/uninstaller
- **运行中 App（Safety Database）**：Safari、Chrome、Electron App、JetBrains 等**必须全部进程退出**才能清其缓存；CleanMyMac 征得同意后退出它们、清理后再重新打开；数据库还硬编码了例外（如 Spotify 的离线曲库放在缓存目录里，不能当缓存删）。https://macpaw.com/support/cleanmymac/knowledgebase/safety-database
- **FDA**：首次 Smart Care 扫描时注册组件；Assistant 给出“允许完全磁盘访问”建议并打开系统设置；Big Sur 11.4+/Monterey 需为 CleanMyMac、Health Monitor、Menu 三个组件分别授权。https://macpaw.com/support/cleanmymac/knowledgebase/full-disk-access
- **特权 Helper（CleanMyMac Agent）**：第一次执行特权操作（系统缓存/日志、语言文件、Xcode 文件、维护脚本、卸载 MAS App）时输入管理员密码按需安装；平时不活动、随 App 退出；可通过 “Deauthenticate” 移除；MAS 版没有。https://macpaw.com/support/cleanmymac/knowledgebase/cleanmymac-agent
- **忽略列表**：每个分类一个 + 全局 “Other”；System Junk 忽略列表**预填“语言与地区”中的语言且不可移除**。
- **MAS 版缺失**：Broken Login Items、Deleted Users、iOS 备份、语言文件、系统缓存/日志、通用二进制、全部维护任务、Agent。

### 3.2 CleanMyMac CLI v1.0.0（MacPaw，2026-07 新出，面向开发者）

- `clean dev`：Homebrew、npm、Yarn、pnpm、pip、Poetry、uv、Cargo、Go、CocoaPods、Docker、VS Code、JetBrains、Maven、Gradle、Bun、Deno、mise 的缓存；`clean junk`：用户日志 + Xcode DerivedData / Device Support / Module Cache / Documentation Cache；`clean ai`：AI 工具垃圾；`clean trash`：系统与已挂载卷的废纸篓。
- `purge`：扫描 `~/Projects ~/Code ~/dev ~/GitHub ~/Workspace`（或指定路径），目标 `node_modules .next .turbo target .build .venv venv __pycache__ Pods DerivedData vendor cmake-build-*`，按项目分组；**超过 7 天的产物默认勾选，更新的列出但不勾选**。
- `analyze` 只读终端磁盘浏览；`optimize purgeable` 请求系统释放可清除空间；`ignore add <path>` 保护路径；`--force` 跳过确认。https://github.com/MacPaw/cleanmymac-cli/wiki/Commands

### 3.3 BuhoCleaner 1.17.1

- **Flash Clean** 分类：User Cache Files、System Log Files、Browser Cache、Unused DMG Files、User Log Files、System Cache Files、Xcode Junk、Trash Can；**选中默认集合之外的项会弹确认框**；偏好设置里每个分类有勾选框 + “Auto Select” + “恢复默认”；Flash Clean / App Uninstall / Large Files 都有“排除扫描列表”；1.9.2 起有 “Purgeable Space Clean”。https://www.drbuho.com/buhocleaner/guide/flash-clean
- **Large Files**：默认 ≥50MB（可调），分 All/Audio/Video/Images/Documents/Archives/Other，按名称/大小/最后打开时间排序。
- **Duplicates**：用户添加文件夹；Auto Select › “Smart Select”；偏好设置：扫描隐藏文件夹、跳过小文件、忽略文件夹、忽略扩展名、**“Selection Rules”设置文件夹优先级**；1.9.5 起有 “Similar” 标签（Home / 照片图库 / 音乐文件夹）。https://www.drbuho.com/buhocleaner/guide/duplicate-file
- **App Uninstall**：Leftovers 标签；“大而旧”筛选（100MB/500MB/1GB/5GB 且 3/6/12 个月未打开）；不兼容 App；按来源/厂商分组；“Deep Uninstall” 对 100+ App 有定制规则（Adobe、Office、Parallels、Spotify、OneDrive、Zoom）。
- **磁盘空间分析**（Toolkit）：左侧带勾选框的大小排序列表 + 右侧当前层级的 treemap 方块，双击下钻，删除前预览。
- **权限**：FDA 横幅 “Please authorize full disk access to find more result” + “Grant Access” 按钮，引导勾选后 “退出并重新打开”；特权 Helper 位于 `/Library/PrivilegedHelperTools/com.drbuho.BuhoCleaner.PrivilegedHelper`，首次需要时安装，用于删除受保护文件、系统日志/缓存、卸载 MAS App 等；**因审核限制（卸载 App）不上 MAS**。https://www.drbuho.com/buhocleaner/guide/helper-tool ・ https://www.drbuho.com/buhocleaner/faq

### 3.4 DaisyDisk 4.34

- **旭日图（Sunburst）**：彩色扇区是文件夹、灰色是文件，宽度∝大小、预先排序；极小项合并为半透明 “smaller objects”；悬停在侧栏显示内容、点击下钻、点中心返回；**删除线**标出扫描后在外部被改动的项（提示重扫）；**紫色**为受限项（需管理员扫描）；虚拟项 **“hidden space”** 细分为 purgeable、其它 APFS 卷、“still hidden”。https://daisydiskapp.com/guide/4/en/UnderstandingSunburst/
- **Collector（收集器）**：把扇区拖到底部收集器（或 ⌘⌫），点 Delete 前文件不动；可展开审阅、拖回；拒收 `/System`、`/Library`、Home 根目录和合并项；点 Delete 后有 **5 秒取消窗口**；**永久删除而不进废纸篓**（理由：“这样空间才真正被回收”）。https://daisydiskapp.com/guide/4/en/DeletingFiles/
- **Purgeable**：APFS 上可清除空间无法扫描，只能作为宏观项展示；磁盘概览把 purgeable 算作可用空间（与 Finder 一致）；把 “purgeable” 拖进收集器会强制系统清除（仅直销版，耗时 2–10 分钟，通常仍剩 7–10GB）。https://daisydiskapp.com/guide/4/en/PurgeableSpace/
- **快照**：hidden space 下的 “snapshots” 子项列出快照及估算大小，可删除；**快照大小仅供参考、不计入总数（块共享）**；第三方快照（如 CCC）算 “still hidden”；MAS 版无估算、需在终端删除。https://daisydiskapp.com/guide/4/en/Snapshots/
- **管理员扫描**（仅直销版、仅本地 APFS/HFS+）；FDA 引导：把弹跳的 App 图标拖进系统设置列表并重启，强调“只读取元数据”；**APFS 克隆（4.34 起）和硬链接只计一次**；云盘远程扫描（Dropbox/Google Drive/OneDrive/Box，不在本地缓存）。

### 3.5 GrandPerspective / OmniDiskSweeper

- GrandPerspective：Treemap（每个文件一个矩形，面积∝大小；3.6 起可按大小着色）；按名称/路径/大小/类型/硬链接/包 的过滤器，可用于遮罩、过滤视图或扫描时排除；刷新/重扫对比清理前后；**删除默认禁用**（需在设置中开启），删除=移到废纸篓，删除文件夹会连带扫描后新增或未显示的文件；3.6.1 起检查 FDA。https://grandperspectiv.sourceforge.net/HelpDocumentation/NavigatingViews.html
- OmniDiskSweeper：Finder 式分栏，按大小从大到小排列，可直接移到废纸篓或打开；无图形。https://www.omnigroup.com/more

### 3.6 AppCleaner（FreeMacSoft）3.7 / App Cleaner & Uninstaller（Nektony）10

- **AppCleaner**：把 App 拖进窗口 → 列出关联文件 → 删除；列表模式还显示 Widgets、插件；**SmartDelete** 监视废纸篓，App 被扔进废纸篓时提议删除关联文件；偏好设置：显示受保护 App、保护 macOS 自带 App、**保护运行中的 App**、自定义保护列表；3.6.4 检测到 App 在磁盘映像中时改为提议删除 DMG 本身；3.6.8 系统 App 不能删（SIP）但可搜索其关联文件；3.7 提示 FDA、改进 “Application Scripts” 中的关联文件搜索；3.2 起可“撤销上次删除”（即进废纸篓）。**匹配算法闭源、未公开**。https://freemacsoft.net/appcleaner/releasenotes.html
- **Nektony**：App 位置 `/Applications`、`~/Applications`、`/System/Applications` + 自定义；Expert Mode 按类别展示文件树：Executables、Application Support、Plugins、Shared、Library、Growl、Caches、Containers、Preferences、Logs、Cookies、Crash Reports、Settings Panes、Login Items、Dock Icon、Supported Document Types；还会找“非标准目录”；同厂商 App 分组（如 “1Password Group”）；**Reset Application**（保留可执行文件；文档建议取消勾选 Application Support 和 Containers，因为可能有用户数据）；**Remains**（已删除 App 的残留，按创建它的 App 名分组）；Extensions 区：安装包（.dmg/.pkg）、浏览器扩展、屏保、设置面板、互联网插件、小组件；设置：“检测移入废纸篓的 App 并提议完整移除”（需 FDA）、显示系统 App（只能重置不能删）、Skip List、**默认“移到废纸篓”，可选永久删除**、删除历史可恢复（仅废纸篓模式）、未使用 App 提醒（可调“过期”标准）、Apple Intelligence “AI App Summary”。https://nektony.com/help/app-cleaner

### 3.7 DevCleaner for Xcode 2.8.0（`DevCleaner/Model/XcodeFiles.swift`）

| 类别 | 路径（均在 `~/Library/Developer/` 下） | 默认勾选 |
|---|---|---|
| Device Support | `Xcode/{iOS,watchOS,tvOS,visionOS,macOS} DeviceSupport/*` | 是，**每个 OS 保留最新版本**（合并架构变体） |
| Archives | `Xcode/Archives` + 自定义归档目录 | 否；解析每个 `.xcarchive` 的 Info.plist 展示名称、日期、bundle id、版本、是否上传成功 |
| Derived Data | `Xcode/DerivedData` + 自定义位置（跳过 `ModuleCache`） | 否；从 `info.plist` 的 `WorkspacePath` 显示真实项目路径 |
| Documentation Cache | `Xcode/DocumentationCache/*/<Xcode版本>` | 否 |
| Old Logs | `Xcode/iOS Device Logs`（按 iOS 版本分组） | 是，**保留最新** |
| Old Documentation | `Shared/Documentation` | 否 |

不覆盖 CoreSimulator 设备与运行时、SwiftUI Previews、SwiftPM 与 `~/Library/Caches` 下的 Xcode 缓存；`FileManager.removeItem` **永久删除**；清理前确认，**Xcode 运行时警告**；沙盒版用预先指向 `~/Library/Developer` 的打开面板获取安全书签；有 CLI `dev-cleaner clean [all|device-support|archives|derived-data|docs-cache|old-logs|old-documentation]`。https://github.com/vashpan/xcode-dev-cleaner

### 3.8 npkill 1.0.0 / kondo v0.9（项目构建产物）

**npkill profiles**（默认 `node`，`all` = 全部；每个目标带 `nextTo`/`contains` 守卫）https://github.com/voidcosmos/npkill/blob/main/docs/profiles.md

| Profile | 目标与守卫 |
|---|---|
| node | `node_modules`、`.angular`（无条件）；`.next .nuxt .svelte-kit .parcel-cache`（旁边有 package.json）；`.nx`（旁边有 nx.json）；`.output`（内含 nitro.json）；`.vite`（内含 deps）；`.turbo`（旁边有 turbo.json）；`storybook-static`、`.docusaurus`；`coverage`（内含 coverage-final.json / lcov.info / clover.xml） |
| python | `__pycache__`；`.pytest_cache .mypy_cache .ruff_cache`（内含 CACHEDIR.TAG）；`.tox`、`.nox`；`.venv venv env`（**仅当内含 pyvenv.cfg**） |
| java / android | `target`（旁边有 pom.xml）；`build`、`.gradle`（旁边有 Gradle 文件）；`.cxx` |
| dotnet | `obj`（内含 project.assets.json） |
| rust | `target`（旁边有 Cargo.toml） |
| elixir | `_build`、`deps`（旁边有 mix.exs）；`.elixir_ls` |
| haskell | `dist-newstyle`、`.stack-work` |
| scala | `target`、`.bloop`、`.metals` |
| cpp | `CMakeFiles`、`cmake-build-debug/release` |
| unity | `Library`（旁边有 Assets 和 ProjectSettings） |
| unreal | `Intermediate`、`DerivedDataCache` |
| godot | `.import`、`.godot` |
| 其它 | clojure `.cpcache`；elm `elm-stuff`；php `vendor`（含 autoload.php）；dart `.dart_tool`、`build`；swift `.build`；zig `.zig-cache`、`zig-cache`、`zig-out`；terraform `.terraform` |

- **敏感路径默认隐藏**（`--include-sensitive` 才显示并带警告图标）：`~/.config`、`~/.local/share`、`~/Library`、`~/.cache`、`$HOME` 下除 `.npm`/`.pnpm` 外的所有隐藏顶层目录、`/Applications/*.app/` 内部。**永不进入**：`.git .svn .hg .Trash .Trashes .Spotlight-V100 .fseventsd .nvm .rvm .rustup .pyenv .rbenv .asdf .deno .volta .bun .vscode .idea …`。“最后修改”= 项目目录内（跳过 node_modules、.git、coverage、dist、符号链接）最新文件 mtime；`--older-than N` 天；`rm -rf` **永久删除**；`--dry-run`。https://github.com/voidcosmos/npkill/blob/main/src/core/services/files/files.service.ts

**kondo**（标记文件 → 删除目录）https://github.com/tbillington/kondo/blob/master/kondo-lib/src/lib.rs

| 类型 | 标记文件 | 删除目录 |
|---|---|---|
| Cargo | Cargo.toml | `target`、`.xwin-cache` |
| Node | package.json | `node_modules`、`.angular` |
| React Native | package.json + `ios/` 或 `android/` | `node_modules`、`android/build`、`android/.gradle`、`ios/build`、`ios/DerivedData`、`ios/Pods`、`.expo`、`.metro` |
| Unity | Assembly-CSharp.csproj | `Library`、`Temp`、`Obj`、`Logs`、`MemoryCaptures`、`Build`、`Builds` |
| Stack / Cabal | stack.yaml / cabal.project | `.stack-work` / `dist-newstyle` |
| SBT / Maven | build.sbt / pom.xml | `target`、`project/target` / `target` |
| Gradle | build.gradle(.kts) | `build`、`.gradle` |
| CMake | CMakeLists.txt | `build`、`cmake-build-debug`、`cmake-build-release` |
| Unreal | *.uproject | `Binaries`、`Build`、`Saved`、`DerivedDataCache`、`Intermediate` |
| Jupyter | *.ipynb | `.ipynb_checkpoints` |
| Python | *.py | `.mypy_cache`、`.nox`、`.pytest_cache`、`.ruff_cache`、`.tox`、`__pycache__`、`__pypackages__`（v0.9 还删 `.venv`，master 已于 2026-01-28 移除） |
| Pixi | pixi.toml | `.pixi` |
| Composer | composer.json | `vendor` |
| Pub (Dart/Flutter) | pubspec.yaml | `build`、`.dart_tool`、`linux/flutter/ephemeral`、`windows/flutter/ephemeral` |
| Elixir | mix.exs | `_build`、`.elixir-tools`、`.elixir_ls`、`.lexical`（不删 `deps`） |
| Swift | Package.swift | `.build`、`.swiftpm` |
| Zig | build.zig | `zig-cache`、`.zig-cache`、`zig-out` |
| Godot 4 | project.godot | `.godot` |
| .NET | *.csproj / *.fsproj（非 Godot/Unity） | `bin`、`obj` |
| Turborepo | turbo.json | `.turbo` |
| Terraform | .terraform.lock.hcl | `.terraform` |
| CocoaPods | Podfile | `Pods` |

kondo 按项目逐个询问 `[y]es/[n]o/[a]ll/[q]uit`，`-o 3M` 按年龄筛选，`fs::remove_dir_all` **永久删除**。

### 3.9 OnyX 5.1.3 / Cleaner One Pro 6.6.9（只列增量）

- OnyX：每个 macOS 版本一个构建；Maintenance 分 Rebuilding（各类数据库与索引）、Cleaning（System / Applications / Internet / 日志与报告）、Misc；5.1.x 新增删除“下载的屏保”和“所有用户下载的壁纸”、Junk Items，并加入 App 卸载（可选保留主程序）。相关：Aerial 屏保视频位于 `/Library/Application Support/com.apple.idleassetsd/Customer`，可达约 20GB（Dr.Buho 文章）。https://www.titanium-software.fr/en/onyx_release.html ・ https://www.drbuho.com/how-to/clear-system-storage-mac
- Cleaner One Pro：相似照片 + **模糊照片 + 截图**；大文件 ≥10MB（分档 500MB–1GB、1–5GB、>5GB），可把文件“锁定”进保护列表，标记“与云盘同步的本地文件”；清理**可移动存储**上的垃圾；Disk Map 按文件类型着色；重复文件按内容“识别原件”自动选择；趋势科技文档明确“删除的文件无法恢复（永久删除）”。https://helpcenter.trendlife.com/en-us/article/tmka-09127/

---

## 4. 开源产品深挖

### 4.1 腾讯柠檬清理（Lemon Cleaner）

源码：https://github.com/Tencent/lemon-cleaner/tree/2ed3d0444719c974ed9599dc78de095322cb60a8 （下文文件路径均相对此 commit）

#### 4.1.1 规则引擎架构（值得直接借鉴为我们的规则 DSL）

- 清理规则是**数据驱动的 XML**：直销版 `LemonClener/LemonClener/libcleaner/garbage1_zh.xml` / `garbage1_en.xml`（`version="2024.03.21.1"`）；App Store 版（沙盒的“柠檬清理 Lite”）用 `garbage_appstore_zh.xml`（`version="2019.07.09.1"`），**沙盒版条目明显更少**：没有系统缓存、系统日志、无用语言、iOS 备份、下载、Edge、模拟器等——这是“上架 App Store 就会被沙盒砍掉大部分能力”的直接证据。
  - https://github.com/Tencent/lemon-cleaner/blob/2ed3d0444719c974ed9599dc78de095322cb60a8/LemonClener/LemonClener/libcleaner/garbage1_zh.xml
- 官网宣传的“对上百款软件提供定制化清理方案”（微信、QQ、各类 App 专项）历史上来自**服务端下发的知识库 XML**（落地路径 `~/Library/Application Support/com.tencent.lemon/KnowledgeCh/2`，App Store 版 `~/Library/Application Support/com.tencent.LemonLite/KnowledgeCh/2`），**该规则库从未开源**。当前 main 分支在解析前会主动删除这个下载文件、只用内置 XML（`libcleaner/QMXMLParseManager.m` 的 `_safeRemoveKnowledgeFileIfNeeded` / `startParaseXML`）。所以开源仓库能看到的是：**内置 XML 规则 + 一组硬编码“特殊扫描器”**（微信、Xcode、邮件附件、缓存枚举、已删应用残留、多语言、安装包、通用二进制瘦身）。
- XML 语义：
  - `category`（系统垃圾 / 应用垃圾 / 上网垃圾）→ `item`（`recommend`=默认是否勾选；`fastmode`=是否进入首页“快速扫描”；`bundleid`=关联 App；`defaultstate`）→ `action`（`type`=`file`/`dir`/`language`/`appcache`/`mail`/`archive`/`soft`…；可单独带 `recommend`；`appversion` 正则可按 App 版本切换规则，如 Opera ≤12 与 ≥13 路径不同）→ `path`。
  - `path`：`type="abs"` 绝对路径（允许正则段如 `(.+)`）；`type="special"` 如 `SystemTempDir` = `NSTemporaryDirectory()` 的父目录 + `/C`，即 `$(getconf DARWIN_USER_CACHE_DIR)`（`/private/var/folders/xx/yyyy/C/`），`value1` 再拼接 bundle id；`level`：`0`=该路径本身作为一个结果，`1`=逐个直接子项，`-1`=递归到文件；`filename`=文件名正则（如 `.+\.ipsw`）。（`libcleaner/QMFilterParse.m`）
  - `filter`：`column` ∈ filename / filepath / filesize / time / subfilecount / subfilepath / bundleid / laungeuagekey / app(`signed`)；`relation` ∈ is / begin with / end with / contains / match(正则) / greater / smaller；`action` ∈ include / exclude；可组合，如 `(8+(9|10|11))`。

#### 4.1.2 内置规则全集（直销版 garbage1_zh.xml）

| ID | 类别 / 名称 | 路径（level） | 匹配条件 | 默认勾选 | 备注 |
|---|---|---|---|---|---|
| 1001 | 系统垃圾 / 系统缓存 | `/Library/Caches`（1） | 排除 `com.apple.Spotlight`、路径含 `/Library/Caches/Desktop Pictures/`、`/Library/Caches/ColorSync/`、`Aerial` | 是 | 需 root（由特权 daemon 删除） |
| 1002 | 系统垃圾 / 系统日志 | `/Library/Logs/`（1） | 大小 >10000 字节；排除 `DiagnosticReports` 子目录 | 是 | 需 root |
| 1002 | 同上 | `/Library/Logs/DiagnosticReports`（0） | 整体 | 是 | |
| 1002 | 同上 | `/private/var/log/asl/`（0）、`/private/var/log/DiagnosticMessages/`（0） | 整体 | 是 | 老系统遗留目录 |
| 1002 | 同上 | `/private/var/log/cups/`（1） | >10KB 且文件名匹配 `^access.log*` / `^page.log*` / `^error.log*` | 是 | |
| 1002 | 同上 | `/private/var/log/`（1） | >10KB 且匹配 `.+\.out` / `.+\.log\..+` / 以 `log` 结尾 | 是 | |
| 1002 | 同上 | `/private/var/db/diagnostics`（0） | 整体 | 是 | 统一日志库（logd 自轮转），删除即丢失系统日志历史，**我们不建议默认勾选** |
| 1003 | 系统垃圾 / 无用语言文件 | `/Applications/` 下所有 `.app`（-1） | 删除 `Contents/Resources/*.lproj`（及内嵌 framework 的 lproj）；保留：系统首选语言、`en`、`zh*`、用户配置的保留语言；跳过 bundle id 以 `com.apple` 开头、`com.apple.dt.Xcode`、`com.microsoft*`、路径含 `1Password` / `IINA`、**含 `Contents/PlugIns` 的 App**（注释：Safari 扩展会出 bug） | 是（但 `fastmode=NO`） | **不检查代码签名**（XML 里定义了 `app is signed` 过滤器 54，但此项未引用）→ 会破坏签名，见第 9 章 |
| 1004 | 系统垃圾 / iOS 照片缓存 | `~/Pictures/iPod Photo Cache/`（dir, 1） | 子文件数 >1 或含 `Photo DataBase` | 是 | |
| 1005 | 系统垃圾 / iOS 软件升级包 | `~/Library/iTunes/`（-1） | 文件名 `.+\.ipsw` | 是 | |
| 1008 | 系统垃圾 / iOS 设备备份 | `~/Library/Application Support/MobileSync/Backup`（1） | 每个备份目录一项 | **否** | 提示“清理前请确认备份可删”；需完全磁盘访问 |
| 1006 | 系统垃圾 / 废纸篓 | `~/.Trash/`（1） | 含隐藏文件、清空目录 | **否** | |
| 1007 | 系统垃圾 / 下载 | `~/Downloads`（1） | 每个子项 | **否** | |
| 2101 | 应用垃圾 / Xcode | `~/Library/Caches/com.apple.dt.Xcode/`（1）+ `$DARWIN_USER_CACHE_DIR/com.apple.dt.Xcode` | | 是 | 仅 Xcode 已安装时显示 |
| 2101 | 同上 / DerivedData | `~/Library/Developer/Xcode/DerivedData/`（1） | | 是 | App Store 版另有 `DerivedData/ModuleCache.noindex/` |
| 2101 | 同上 / iOS DeviceSupport | `~/Library/Developer/Xcode/iOS DeviceSupport/`（1） | | 否 | |
| 2101 | 同上 / macOS DeviceSupport | `~/Library/Developer/Xcode/macOS DeviceSupport/`（1） | | 否 | |
| 2101 | 同上 / Archives | `~/Library/Developer/Xcode/Archives/`（-1） | `.+\.xcarchive` | 否 | 含 dSYM，删除后无法符号化线上崩溃 |
| 2101 | 同上 / Device Logs | `~/Library/Developer/Xcode/iOS Device Logs/`（0）、`~/Library/Developer/Xcode/DeviceLogs/`（0） | | 否 | |
| 2101 | 同上 / DocumentationCache | `~/Library/Developer/Xcode/DocumentationCache/`（0） | | 否 | |
| 2101 | 同上 / Simulator | `~/Library/Developer/CoreSimulator/`（0，整体！） | | 否 | 会删除所有模拟器及其数据，过于粗暴 |
| 2101 | 同上 / Simulator Runtimes | `/Library/Developer/CoreSimulator/Volumes/(.+)/Library/Developer/CoreSimulator/Profiles/Runtimes/`（1）、`/Library/Developer/CoreSimulator/Profiles/Runtimes/`（1） | | 否 | 删除时先 `xcrun simctl runtime list` 解析 iOS 段，再调用 `xcrun simctl runtime delete <id>`（`QMCleanerManager/QMRemoveManager.m`） |
| 2102 | 应用垃圾 / Sketch | `~/Library/Caches/com.bohemiancoding.sketch3/`（-1）+ `SystemTempDir/com.bohemiancoding.sketch3` | | 是 | |
| 2102 | 同上 / 日志 | `~/Library/Application Support/com.bohemiancoding.sketch3/crash.log/`（0）、`~/Library/Logs/com.bohemiancoding.sketch3/`（1） | | 是 | |
| 2102 | 同上 / “Sketch 缓存数据” | `/.DocumentRevisions-V100/`（0） | | 否 | **这是系统“文档版本”库（所有 App 共用），绝不应作为某 App 的垃圾** |
| 301 | 上网垃圾 / Mail 缓存 | `~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads/`（1）；`~/Library/Mail/`（mail 扫描器） | 见下文邮件附件规则 | **否** | 需完全磁盘访问 |
| 306 | 上网垃圾 / Safari | `~/Library/Caches/com.apple.Safari/`、`~/Library/Caches/Metadata/Safari/`、`~/Library/Containers/com.apple.Safari.CacheDeleteExtension/`、`~/Library/Caches/com.apple.Safari.SafeBrowsing/`、`~/Library/Caches/com.apple.safaridavclient/`（均 1） | | 是 | |
| 307 | 上网垃圾 / Chrome | `~/Library/Caches/Google/Chrome/Default/Cache/`（0） | | 是 | **只覆盖 Default profile** |
| 308 | 上网垃圾 / QQ 浏览器 | `~/Library/Caches/QQBrowser2/Default/Cache/`（0） | | 是 | |
| 309 | 上网垃圾 / Opera | Opera ≤12：`~/Library/Caches/Opera/`、`~/Library/Application Support/Opera/application_cache`；Opera ≥13：`~/Library/Application Support/com.operasoftware.Opera/GPUCache`、`~/Library/Caches/com.operasoftware.Opera` | 按 `appversion` 正则选择 | 是 | |
| 310 | 上网垃圾 / Firefox | `~/Library/Caches/Firefox/`（0） | | 是 | |
| 311 | 上网垃圾 / Edge | `~/Library/Caches/Microsoft Edge/Default/Cache/`（0） | | 是 | |
| 312 | 上网垃圾 / 下载日志 | `~/Library/Preferences/com.apple.LaunchServices.QuarantineEventsV2` | | 是 | 隐私项，几乎不占空间 |

#### 4.1.3 动态“应用缓存 / 残留缓存”枚举（`libcleaner/QMSpecialClean/QMCacheEnumerator.m`）

- 枚举三处根目录的**直接子项**：`~/Library/Caches/*`、`~/Library/Containers/*/Data/Library/Caches/*`、（仅直销版）`$DARWIN_USER_CACHE_DIR/*`（`/private/var/folders/xx/yyyy/C/*`）。
- 只保留**名字含 `.`（像 bundle id）且不含 `Extension`** 的目录。
- 再把每个目录**归属到已安装 App**：目录名 == bundle id；或以 `bundleid.` 开头；或目录名按 `.` 拆分后某段（去掉非字母、转小写）== App 的 `CFBundleName`（去掉非字母；中文名不做此处理）；或 bundle id 末段相同且前缀互相包含。特例：`163music` 去数字后会与系统 `music` 冲突，单独处理。归属不到任何 App 的，作为“残留缓存”展示。
- 三处根目录分别套用一组排除过滤器（XML filter 73/74/75），汇总如下（**这是 Lemon 积累多年的“缓存目录黑名单”，强烈建议继承**）：
  - Apple 系统缓存：`com.apple.dock`、`com.apple.dock.iconcache`、`com.apple.appstore`、`com.apple.FontRegistry`、`com.apple.LaunchServices-*`、`com.apple.Safari`、`com.apple.IconServices`、`com.apple.Spotlight`、`~/Library/Caches/Metadata/`、`~/Library/Caches/com.apple.appstoreagent`（注释：macOS 15 清理后 App Store 无法显示待更新列表）、`~/Library/Caches/com.apple.preference.desktopscreeneffect.desktop/`、路径含 `Desktop Pictures`、`ColorSync`、`Aerial`。
  - 由浏览器专项处理、避免重复/误删：路径含 `Chrome` / `QQBrowser` / `Opera` / `Firefox` / `Safari` / `safari`，`~/Library/Caches/Google/`，`~/Library/Containers/com.apple.Safari.CacheDeleteExtension/`、`com.apple.Safari.SafeBrowsing`、`com.apple.safaridavclient`。
  - 微软全家：`~/Library/Caches/Microsoft*`、`~/Library/Containers/com.microsoft.*`、`/private/var/folders/*/*/com.microsoft.*`、bundle id `com.microsoft*`。
  - Logic Pro：路径含 `Logic Pro` / `com.apple.logic` / `com.apple.STMExtension` / `Logic`。
  - 微信：`~/Library/Caches/com.tencent.xinWeChat/`（注释“微信生成在 Library cache 的问题”）；以及（过滤器已定义，供服务端规则引用）`~/Library/Containers/com.tencent.qq`、`~/Library/Containers/com.tencent.xinWeChat`、`~/Library/Caches/com.alibaba.DingTalkMac`、`~/Library/Containers/5ZSL2CJU2T.com.dingtalk.mac`、`~/Library/Caches/IntelliJIdea`。
  - 其它：路径含 `1Password`（注释：误删插件）、`~/Library/Caches/codes.rambo.AirCore`、路径含 `.app`、若干游戏（`com.rovio.mac.badpiggies`、`com.naturalmotion.csrracingmac`、`com.glu.macos.*`）、`Axure-`、`com.hex-rays.IDA`、Steam（`.+\.[sS]team.*`）。

#### 4.1.4 已删除应用的残留（`QMSpecialClean/QMAppLeftScan.m`）

- 以 XML 指定目录（典型是 `~/Library/Preferences`）中**以 bundle id 命名的文件**为锚点：对 `com.foo.bar.plist`，依次尝试 `com.foo.bar` → `com.foo` …，只要 `NSWorkspace absolutePathForAppBundleWithIdentifier` 能解析到任何 App 就视为“仍安装”。
- 已安装集合 = `/Applications` 扫描到的 .app（跳过包内部）+ 本地软件管理器列表；**同厂商保护**：只要任何已安装 App 的 bundle id 前两段（如 `com.tencent.`）与候选残留前缀相同，就不判为残留（宁漏勿删）。
- 对每个确认的残留，再在其它目录按“去空格的 App 名（bundle id 末段）大小写不敏感相等”或“文件名 == bundle id”收集同伙文件。

#### 4.1.5 多语言、二进制瘦身、开发者垃圾（`QMSpecialClean/QMAppUnlessFile.m`）

- 多语言：见 1003；语言 ID 归一化（`zh-Hans`/`zh-Hant` → `zh`）后与保留表比较；结果按“语言”聚合展示。
- 通用二进制瘦身（`scanAppGeneralBinary`）：遍历已安装 App 的 `Contents/MacOS`、`Contents/Frameworks`、`Contents/Library`，用 `/usr/bin/file` 判断同时含 `x86` 与 `arm64` 的可执行文件，裁掉非本机架构；白名单：`com.apple.Safari`、`com.apple.dt.Xcode`、`com.apple.appleseed.FeedbackAssistant`、`com.microsoft.VSCode`、`com.parallels.desktop.console`。（由服务端规则启用，内置 XML 未启用。）
- “开发者垃圾”（`scanDeveloperJunck`）：App 包内 framework 的 `Headers` 目录、`designable.nib` / `info.nib` / `classes.nib` 等。同样修改 App 包，**必破签名**。
- 安装包（`scanAppInstallPackage`）：在 `~/Downloads`、`~/Desktop`、`~/Library/Containers/com.tencent.WeWorkMac/Data/Documents/Profiles`（企业微信收到的文件！）中用 `mdfind 'kMDItemKind == "Disk Image" || kMDItemKind == "磁盘映像"'` 找 dmg，跳过 `.img`。

#### 4.1.6 微信 / 企业微信 / QQ 专项

1. 清理（`QMSpecialClean/QMWechatScan.m`，根路径来自服务端规则；判定逻辑在 `libcleaner/QMCleanUtils.m`）：
   - 版本识别：微信 3.x 标志文件 `~/Library/Containers/com.tencent.xinWeChat/Data/Library/Caches/com.tencent.xinWeChat/Cache.db` 或 `.../Data/Library/HTTPStorages/com.tencent.xinWeChat/httpstorages.sqlite`；微信 4.x 标志文件 `~/Library/Containers/com.tencent.xinWeChat/Data/Documents/app_data/lock/lock.ini` 或 `.../Documents/xwechat_files/all_users/config/global_config.crc`；路径含 `/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files` 即按 4.x 处理。
   - 3.x：在 `.../Message/MessageTemp/` 下用 `mdfind` 找名为 `Avatar` / `Image` / `File` / `Video` / `Audio` 的文件夹；图片只取 jpg/jpeg/png/gif，并拆成“90 天内”和“90 天前”（`find -mtime +90`）两项。
   - 4.x：直接列出 `xwechat_files/<wxid>/temp/head_image`（头像）、`msg/attach`（聊天图片）、`msg/file`（接收文件）、`msg/video`（视频）整个目录；**装了 4.x 时隐藏“语音”项**（注释：不知道 4.x 语音存放位置）。
2. “文件搬家”（`localPod/LemonFileMove`，把聊天文件迁到外置盘，而不是删除——对“不敢删”的用户很有价值）：
   - 微信 3.x：`~/Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/` 下 `.../Message/MessageTemp/<会话>/{Image,File,Video}`；
   - 微信 4.x：`~/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/<wxid>/msg/{attach,file,video}`；
   - 企业微信：`~/Library/Containers/com.tencent.WeWorkMac/Data/Documents/Profiles/<id>/Caches/{Images,Files,Videos}`；
   - QQ 旧版：`~/Library/Containers/com.tencent.qq/Data/Library/Caches/{Images,Files,Videos}`；QQ NT：`~/Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/nt_qq_<hash>/nt_data/{Pic,File,Video}`；
   - 可按“某日期之前/之后”拆分。

#### 4.1.7 邮件附件（`libcleaner/QMMailUtil.m`）

- 读 `~/Library/Mail/PersistenceInfo.plist` 的 `LastUsedVersionDirectoryName`（如 `V10`），遍历 `~/Library/Mail/<Vx>/<账户UUID>/<邮箱>.mbox/.../Attachments/`；另加 `~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads/`（右键“存储到下载”的附件）。默认不勾选。

#### 4.1.8 安全机制

- **路径白名单（`libcleaner/LMCleanPathAllowlist.m`）**：任何待删绝对路径必须位于以下前缀之一：当前用户 Home、`$DARWIN_USER_CACHE_DIR`、或 XML 中声明的 abs 路径在第一个 `(` 之前的字面前缀（如 `/Library/Caches`、`/private/var/log`）。`/Users/Shared` 与其它用户 Home 永远拒绝；比较前先展开 `~`、标准化并**解析符号链接**；白名单为空时拒绝一切。
- 枚举时拒绝任何**含符号链接分量**的路径（`QMCleanUtils pathHasUnsafeSymlinkComponent`），并要求结果仍在被扫描根目录之内（`staysUnderVenueKey`）。
- 历史教训（卸载器注释）：FinalShell 的 bundle id 是 `st`，曾因“文件名包含 bundle id 即匹配”导致**所有** LaunchAgent plist 被匹配删除 → 改为正则整词匹配（`localPod/LemonUninstaller/.../LMLocalApp.m`）。
- 首次扫描时 IntelliJ IDEA / Android Studio / PhpStorm 子项默认取消勾选（`QMCleanerManager/QMCleanManager.m`）。

#### 4.1.9 删除方式、运行中 App

- 直销版：经特权守护进程（LemonDaemon，root）删除，类型 `McCleanRemoveRoot` = **永久删除**；部分类型（安装包、`movetrash`）走废纸篓；日志可 `truncate` 为 0 字节而非删除。App Store 版：`NSFileManager removeItemAtPath` 永久删除（仅限沙盒可达路径）。
- 运行中 App：对“需谨慎”项弹列表，用户确认后 `NSRunningApplication terminate` 并轮询等待退出（超时则把该 App 拉到前台）（`QMRemoveManager.m canRemoveWarnItem`）。

#### 4.1.10 大文件 / 重复文件 / 相似照片 / 空间分析 / 卸载

- **大文件**（`localPod/LemonBigOldFile/.../LMBigFileScanManager.m`、`QMLargeOldManager.m`）：`mdfind -onlyin <目录> "kMDItemFSSize > 52428800"`（>50MB，依赖 Spotlight 索引）；排除 `~/Library/`、`~/.Trash/`、`/Library/`；`/System`、`/Applications`、`/bin`、`/cores`、`/sbin`、`/usr` 为受保护目录；排除扩展名 `photolibrary`/`photoslibrary`/`app`/`framework`。筛选维度：大小档 50MB/100MB/500MB/1GB；最后访问时间档 不限/1周/2周/1月/2月/3月/半年/1年/2年；类型分组。删除：如果拿到了 Finder 的 Apple Events 自动化授权就移到废纸篓，否则永久删除。
- **重复文件**（`localPod/LemonDuplicateFile`）：用户选目录；跳过 <200KB；跳过位于 `.svn`/`.git` 仓库内的文件；`.app` 等包作为整体比较，但 `~/Pictures/*.photoslibrary`、Photo Booth 图库会深入内部；排除扩展名 `framework`/`dll`/`jar`/`bin`；受保护目录同上（但允许 iCloud 云盘子路径）。算法：先按大小分组 → MD5（前 10MB）→ >10MB 的文件再加 CRC32 全量校验。**自动选择**：文件名带 ` Copy` / ` copy` / `的副本` / 末尾“空格+数字”的视为副本；若只剩一个非副本则保留它，否则保留**修改时间最新**（并列取创建时间最新）的那个，其余勾选。删除：与大文件相同——先用 AppleScript 测试是否拿到 Finder 的“自动化”授权，拿到则 `NSWorkspace recycleURLs` 进废纸篓，否则 `removeItemAtPath` 永久删除（`QMCoreFunction/.../LMAuthorizationManager.m`）。
- **相似照片**（`localPod/LemonPhotoClean`）：先按创建时间“同一分钟”分组，再算 50×50 灰度指纹逐像素比较，相似度 >0.88 归为一组；提供“智能选择”；支持系统照片库（10.15+ 读 `originals` 目录）。
- **空间分析**（`localPod/LemonSpaceAnalyse`）：Treemap（矩形树图）+ 可下钻列表，悬停气泡显示大小，可在 Finder 中显示。
- **卸载器**匹配规则见第 7 章。

### 4.2 Pearcleaner

源码：https://github.com/alienator88/Pearcleaner/tree/7724df7111bff82ae243301cf701992ef05ecf19 （下文文件路径相对 `Pearcleaner/` 目录）。最新 release **v5.4.3（2025-11-26）**；HEAD 比 5.4.3 多 20 个提交（新增 `comapplepasswordmanager` 跳过前缀、iCloud 密码 NativeMessagingHosts 跳过路径、VS Code/Insiders 拆分条件、`~/.bun/install/cache`、只读 TCC 权限查看器）。README 标注项目 **“On Hold”**（2025 年底停止开发）。许可证 Apache-2.0 + **Commons Clause（禁止售卖）**——付费 App 不要直接搬代码/列表。最低系统 macOS 13。部分底层函数在独立仓库 alienator88/AlinFoundation。

#### 4.2.1 已安装 App 的残留匹配（`Logic/AppPathsFetch.swift`，`AppPathFinder`）

流程（GUI `findPaths()`）：
1. App 本体（路径含 `.Trash` 则跳过；含 `Wrapper` 的 iOS 包装 App 取外层 `.app`）。
2. 容器：`FileManager.containerURL(forSecurityApplicationGroupIdentifier: <bundleID>)`（注意它把 bundle id 当 group id 传）；以及 `~/Library/Containers/<UUID>` 目录——名称须匹配 UUID 正则，且其中 `.com.apple.containermanagerd.metadata.plist` 的 `MCMMetadataIdentifier` **严格等于** bundle id（iOS-on-Mac App 的数据就存在这种 UUID 容器里）。
3. 并发扫描固定位置列表（见下），Web App 跳过此步。
4. 按 App 的硬编码条件强制加入 `includeForce` 路径（存在才加）。
5. Spotlight 补充（只加新结果）。
6. 移除用户排除列表命中项（规范化后做子串匹配）。
7. 去重：标准化、排序、丢弃位于另一已选路径之下的子路径。
8. 加入用户在“孤儿文件”页手动“关联到此 App”的文件。
9. 只剩废纸篓内路径时清空。
10. 计算大小；**全部结果默认勾选**。

**规范化（pearFormat，`Logic/Utilities.swift`）**：只保留 Unicode 字母数字（中日韩字符保留）再转小写；文件去掉最后一个扩展名后再规范化（`com.foo.bar.plist` → `comfoobar`），目录（含 `.app`、`.savedState`）整个名字规范化（`Foo.app` → `fooapp`）。

**收集的标识符**：
- App 名（`kMDItemDisplayName` 去 `.app`）、bundle id；缺名字/bundle id/版本的 App 直接不列出。
- “Entitlements 令牌”（仅当签名含 entitlements 时）：`com.apple.security.application-groups` 的值、`com.apple.developer.icloud-container-identifiers` 的值、`Contents/MacOS` 下 ≥5 字符的可执行文件名（排除 `crashhandler`/`crash handler`/`electron`）、`Contents/*/` 一层内嵌 `.app` 的名字及其可执行文件名（≥5 字符）；临时例外路径类 entitlement 被刻意忽略。
- Team ID（`kSecCodeInfoTeamIdentifier`）。
- 派生令牌：规范化 bundle id；bundle id 末两段（未规范化，保留 `-`/`_`）；规范化 App 名；纯字母 App 名；`.app` 文件名（未规范化）；厂商名（bundle id 恰为 3 段时取第 2 段）；“基础 bundle id”（≥4 段且末段 ∈ {helper, agent, daemon, service, xpc, launcher, updater, installer, uninstaller, login, extension, plugin} 时去掉末段）；去版本号名（正则 `\s+\d+(\.\d+)*\s*$`，“Bartender 6” → “bartender”）。bundle id 只有 1 段且 <5 字符时视为不可用。
- **未使用**：keychain access groups、Sparkle feed 主机名；模糊/Levenshtein 只用于 App 列表搜索框，**从不用于文件匹配**。

**逐项判定顺序**：① 桌面快捷方式（路径含 `/Desktop/`、扩展名 `app`、名字等于 App 名）；② Steam 游戏专属（`steamapps/common/<目录>`、`steamapps/appmanifest_<id>.acf`，id 取自 `<启动器>.app/Contents/MacOS/run.sh` 中 `steam://run/<id>`）；③ Entitlement 令牌（Strict 用相等，Enhanced/Deep 用包含）——命中即返回，**先于**排除条件；④ 每 App 硬编码条件（`exclude` 关键字命中则拒绝，`include` 命中则接受）；⑤ 其余按灵敏度规则 OR。

**灵敏度（`settings.general.searchSensitivity`，默认 Strict，可按 App 临时覆盖）**——“包含”指在规范化名字上做子串判断：

| 规则 | Strict | Enhanced | Deep |
|---|---|---|---|
| Entitlement 令牌 | 相等 | 包含 | 包含 |
| 完整 bundle id | **包含**（UI 文案说“精确”，代码实际是包含） | 包含 | 包含 |
| 基础 bundle id（去 helper 等后缀） | 包含 | 包含 | 包含 |
| App 名 / `.app` 文件名 / 纯字母名 | 相等 | 包含 | 包含 |
| bundle id 末两段 | – | 包含 | 包含 |
| 去版本号名 | – | 包含 | 包含 |
| 厂商名（3 段 bundle id） | – | – | 包含 |
| Team ID | – | – | 包含 |

名称“包含”**没有最小长度限制**；Deep 首次使用弹警告，并提供“搜索文件内容”开关（默认关）。

**Spotlight 补充**：范围仅 `NSMetadataQueryUserHomeScope`，5 秒超时，最多 500 条。Strict：`kMDItemDisplayName ==[cd] 名字或 bundle id`，再后置过滤“末级路径规范化后等于名字或 bundle id”；Enhanced：DisplayName 包含名字 OR `kMDItemPath` 包含 bundle id，无后置过滤；Deep：再加 `kMDItemComment`/`kMDItemCreator`/`kMDItemCopyright`/`kMDItemEncodingApplications`（可选 `kMDItemTextContent`）。**Spotlight 结果绕过跳过列表与每 App 条件**，只受用户排除列表和去重约束。

**搜索位置（`Logic/Locations.swift`，63 个固定项）**：
- Home：`~`、`~/.config`、`~/Documents`、`~/Desktop`、`~/Applications`
- `~/Library`：`~/Library`、`Application Scripts`、`Application Support`、`Application Support/CrashReporter`、`Application Support/Steam/steamapps`（及 `/common`）、`Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments`、`Containers`、`Caches`、`Group Containers`、`HTTPStorages`、`Internet Plug-Ins`、`LaunchAgents`、`Logs`、`Logs/DiagnosticReports`、`Preferences`、`Preferences/ByHost`、`PreferencePanes`、`Saved Application State`、`Services`、`WebKit`
- `~/Library/Caches/` 下的共享 SDK 缓存：`com.apple.helpd/Generated`、`com.crashlytics`、`com.google.SoftwareUpdate`、`com.google.Keystone`、`org.sparkle-project.Sparkle`、`com.segment.analytics`、`SentryCrash`、`Rollbar`、`Amplitude`、`Realm`、`Parse`
- 系统：`/Applications`、`/Users/Shared`、`/Users/Library`（疑似笔误）、`/Users/Shared/Library/Application Support`、`/Library`、`/Library/Application Support`、`/Library/Application Support/CrashReporter`、`/Library/Caches`、`/Library/Extensions`、`/Library/Internet Plug-Ins`、`/Library/LaunchAgents`、`/Library/LaunchDaemons`、`/Library/Logs`、`/Library/Logs/DiagnosticReports`、`/Library/Preferences`、`/Library/PrivilegedHelperTools`、`/private/var/db/receipts`、`/private/tmp`、`/usr/local/{bin,etc,opt,sbin,share,var}`
- 每用户临时/缓存：`$(getconf DARWIN_USER_CACHE_DIR)`、`$(getconf DARWIN_USER_TEMP_DIR)`
- 动态：`~/Library/Application Support` 的每个子目录各算一个位置，但排除 `MobileSync, .DS_Store, Xcode, SyncServices, networkserviceproxy, DiskImages, CallHistoryTransactions, App Store, CloudDocs, icdd, iCloud, Instruments, AddressBook, FaceTime, AskPermission, CallHistoryDB` 以及匹配 `\bcom\.apple\b` 的名字（`Logic/Logic.swift`）
- **不搜索**：`~/Library/Cookies`、`/Library/Audio/Plug-Ins/*`、`~/Library/Mobile Documents`、`/opt/homebrew`、`~/Library/Developer`
- 深度：每个位置测 2 层；`~/Library` 与 `/Library` 测 3 层，但其一级子目录若在 skipDeepSearch 列表中则只测不深入。**厂商父目录规则**：在 Library 根扫描的第 2 层（`Library/A/B/<命中>`）命中时，改为选中 `Library/A/B`，除非 `B` 是标准目录（Application Scripts、Application Support、Caches、Containers、Group Containers、HTTPStorages、Internet Plug-Ins、LaunchAgents、LaunchDaemons、Logs、Preferences、PreferencePanes、PrivilegedHelperTools、Saved Application State、Services、WebKit、Extensions、Frameworks）。

**跳过/排除列表（`Logic/Conditions.swift`）**：
- skipPaths（路径前缀）：`~/.Trash`、`/Library/SystemExtensions`、`/System/Volumes/Preboot/Cryptexes/App/System/Library/CoreServices/PasswordManagerBrowserExtensionHelper.app/Contents/MacOS/PasswordManagerBrowserExtensionHelper`、`~/Library/Application Support/Chromium/NativeMessagingHosts/com.apple.passwordmanager.json`、`~/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.apple.passwordmanager.json`
- skipPrefix（规范化名前缀）：`mobiledocuments`、`reminders`、`dsstore`、`comapplepasswordmanager`。**残留搜索中没有一刀切的 `com.apple.*` 跳过**（允许列表 `comappleconfigurator, comappledt, comappleiwork, …` 实际不生效）。
- skipDeepSearch（Library 根下不深入的一级目录）：Apple, Audio, Bluetooth, ColorSync, Components, CoreAnalytics, CoreMediaIO, DirectoryServices, Filesystems, GPUBundles, Graphics, KernelCollections, OSAnalytics, OpenDirectory, Sandbox, Security, SystemExtensions, SystemMigration, SystemProfiler, StagedDriverExtensions, StagedExtensions, StartupItems；Accessibility, Accounts, AppleMediaServices, Assistant, Assistants, Autosave Information, Biome, Calendars, CallServices, CloudStorage, Contacts, Cookies, DataAccess, DataDeliveryServices, DoNotDisturb, DuetExpertCenter, Finance, FinanceBackup, FrontBoard, GameKit, GroupContainersAlias, HomeKit, IdentityServices, IntelligencePlatform, Intents, KeyboardServices, LanguageModeling, LockdownMode, Mail, MediaAnalysis, Messages, Metadata, Mobile Documents, MobileDevice, News, Passes, PersonalizationPortrait, Photos, PrivateCloudCompute, Reminders, ResponseKit, Safari, SafariSafeBrowsing, SafariSandboxBroker, ScreenRecordings, StatusKit, Suggestions, SyncedPreferences, Translation, UnifiedAssetFramework, Weather, homeenergyd, studentd；Developer, Perl, Ruby, Java, Python, Catacomb, InstallerSandboxes, Trial, Updates, Staging, ContainerManager, Daemon Containers；ColorPickers, Colors, Compositions, Contextual Menu Items, Documentation, DriverExtensions, Favorites, FontCollections, Fonts, Image Capture, Input Methods, Jupyter, Keyboard, Keyboard Layouts, Keychains, Managed Preferences, PDF Services, Printers, QuickLook, Receipts, Screen Savers, ScriptingAdditions, Scripts, Sharing, Shortcuts, Sounds, Speech, Spelling, Spotlight, User Pictures, User Template, Video, WebServer, Workflows；com.apple.AppleMediaServices, com.apple.WatchListKit, com.apple.aiml.instrumentation, com.apple.appleaccountd, com.apple.bluetooth.services.cloud, com.apple.bluetoothuser, com.apple.familycircled, com.apple.iTunesCloud, com.apple.internal.ck。
- 用户可配：App 文件夹（默认 `/Applications`、`~/Applications`）、App 文件排除、孤儿排除；**残留搜索位置本身不可配**。

**硬编码每 App 条件**（条件 bundle_id 是 App bundle id 的**子串**即生效；关键字规范化后做包含匹配）：

| bundle_id | include | exclude | includeForce |
|---|---|---|---|
| com.apple.dt.xcode | com.apple.dt, xcode, simulator | Xcodes / Xcode Cleaner 等工具（com.robotsandpencils.xcodesapp, com.xcodesorg.xcodesapp, com.oneminutegames.xcodecleaner, io.hyperapp.xcodecleaner, available-xcodes, xcodes, cleaner for xcode） | `~/Library/Containers/com.apple.iphonesimulator.ShareExtension` |
| com.robotsandpencils.xcodesapp / com.xcodesorg.xcodesapp | – | com.apple.dt.xcode, xcode cleaner 类 | – |
| us.zoom.xos | zoom | – | – |
| com.brave.browser | brave | – | – |
| com.google.chrome | google, chrome | iterm, chromefeaturestate, monochrome | – |
| com.microsoft.edgemac | – | vscode, rdc, appcenter, office, oneauth | – |
| com.microsoft.teams2 | – | office | – |
| org.mozilla.firefox | firefox | thunderbird | – |
| org.mozilla.thunderbird | – | firefox | – |
| com.logi.optionsplus | logi, logipluginservice | login, logic | – |
| com.microsoft.VSCode | vscode | vscodeinsiders, insiders | `~/Library/Application Support/Code/` |
| com.microsoft.VSCodeInsiders | vscodeinsiders, insiders | – | `~/Library/Application Support/Code - Insiders/` |
| jetbrains（任意 JetBrains IDE） | jcef | – | `~/Library/Application Support/JetBrains/`、`~/Library/Caches/JetBrains/`、`~/Library/Logs/JetBrains/` |
| company.thebrowser.Browser（Arc） | firestore | – | `~/Library/Application Support/Arc/`、`~/Library/Caches/Arc/` |
| com.1password.1password | waveboxapp, sidekick | – | – |
| 其它 | okta、archon.loginhelper、stats(排除 video)、BatteryToolkit、BlueStacks、strongdm、GitHub Desktop、Native Access 等 | | |

**App 类型**：Homebrew Cask（解析 `/opt/homebrew/Caskroom/` 或 `/usr/local/Caskroom/` 的 `*/.metadata/*/*/Casks/*.json`；“卸载后 Homebrew 清理”默认关，开启后执行 `brew uninstall --cask --zap --force <token>`）；App Store App（`appStoreReceiptURL` 存在或 `Wrapper/iTunesMetadata.plist`）无特殊逻辑；Web App（`LSTemplateApplication == true` 或 `CFBundleExecutable == app_mode_loader`）不做文件系统扫描；iOS 包装 App 删除外层并找 UUID 容器；pkg 回执只把 `/private/var/db/receipts/<id>.bom/.plist` 当普通匹配项移到废纸篓，**不调用 `pkgutil --forget`、不读 BOM 找残留**。

**代码里的坑（不要照抄）**：厂商父目录规则会过度捕获（Strict 命中 `~/Library/Application Support/Adobe/Adobe Photoshop 2024` 会选中整个 `Adobe` 目录）；条件 bundle_id 用子串（VS Code 规则也作用于 Insiders、`jetbrains` 对任一 JetBrains IDE 都强制包含共享目录）；扫描 `~`、`~/Documents`、`~/Desktop`、`/Applications` 两层且**全部默认勾选**，Enhanced/Deep 下名字包含 App 名的用户文档也会被选中；Strict 会漏掉 `App-2025-….ips` 这类不含 bundle id 的崩溃日志；删除 LaunchAgent/Daemon plist 前**不 unload**；不处理 kext、系统扩展、登录项（BTM）、TCC 权限。

#### 4.2.2 孤儿文件（已删除 App 的残留，`Logic/ReversePathsFetch.swift`、`Views/ZombieView/ZombieView.swift`）

- 位置（22 个，**只看直接子项**）：`~/Library/` 下 Application Scripts、Application Support、Application Support/Caches、`Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments`、Containers、Caches、HTTPStorages、Internet Plug-Ins、LaunchAgents、Logs、Preferences、PreferencePanes、Preferences/ByHost、Saved Application State、WebKit；`/Users/Shared/Library/Application Support`；`/Library/` 下 Application Support、Application Support/CrashReporter、Internet Plug-Ins、LaunchAgents、LaunchDaemons、PrivilegedHelperTools。**不覆盖** Group Containers、`/Library/Caches`、`/Library/Preferences`、receipts、`/var/folders`。
- 过滤顺序：用户孤儿排除列表 → 路径含 `dsstore` / `daemonnameoridentifierhere` → 规范化名为 32 位十六进制（UUID 容器永远不报）→ 名字包含 skipReverse 任一令牌 → 非普通文件/目录/符号链接 → **与任一已安装 App 相关**（规范化完整路径包含该 App 的 bundle id、App 名或任一 entitlement 令牌，各令牌须 ≥5 字符）→ 命中已安装 App 的条件 include/includeForce。
- skipReverse（规范化名子串）：apple, temporary, btserver, proapps, scripteditor, ilife, livefsd, siritoday, addressbook, animoji, appstore, askpermission, callhistory, clouddocs, diskimages, dock, facetime, fileprovider, instruments, knowledge, mobilesync, syncservices, homeenergyd, icloud, icdd, networkserviceproxy, familycircle, geoservices, installation, passkit, sharedimagecache, desktop, mbuseragent, swiftpm, baseband, coresimulator, photoslegacyupgrade, photosupgrade, siritts, ipod, globalpreferences, apmanalytics, apmexperiment, avatarcache, byhost, contextstoreagent, mobilemeaccounts, mobiledocuments, mobile, intentbuilderc, loginwindow, momc, replayd, sharedfilelistd, clang, audiocomponent, csexattrcryptoservice, livetranscriptionagent, sandboxhelper, statuskitagent, betaenrollmentd, contentlinkingd, diagnosticextensionsd, gamed, heard, homed, itunescloudd, lldb, mds, mediaanalysisd, metrickitd, mobiletimerd, proactived, ptpcamerad, studentd, talagent, watchlistd, apptranslocation, xcrun, ds_store, caches, crashreporter, trash, pearcleaner, amsdatamigratortool, arfilecache, assistant, chromium, cloudkit, webkit, databases, diagnostic, cache, gamekit, homebrew, logi, microsoft, mozilla, sync, google, sentinel, hexnode, sentry, tvappservices, reminders, pbs, notarytool, differentialprivacy, storeassetd, webpush, storedownloadd, fsck, crash, python, discrecording, photossearch, pylint, jamf, scopedbookmarkagent, anonymous, identifier, isolated, nobackup, privacypreservingmeasurement, symbols, stickersd, privatecloudcomputed, tipsd, controlcenter, contactsd, staticcheck, index, segment, sparkle, summaryevents, launchdarkly, identityservicesd, embeddedbinaryvalidationutility, comalienator88, aaprofilepicture, minilauncher, jna, automator, locationaccessstored, spotlight, cef。（短令牌误伤面大：`logi` 会把所有含 “technologies” 的名字也排除。）
- UX：首次扫描前弹“准确性”警告；结果流式分批出现；**默认一个都不勾选**；操作：删除（移入废纸篓）、“排除”（加入孤儿排除列表）、“关联到 App”（之后出现在该 App 的残留列表里）。

#### 4.2.3 开发环境（`Views/DevelopmentView.swift` 的 `PathLibrary`）

| 环境 | 路径 |
|---|---|
| Android Studio | `~/.android/`、`~/Library/Application Support/Google/AndroidStudio*/`、`~/Library/Logs/AndroidStudio/`、`~/Library/Caches/Google/AndroidStudio*/` |
| Cargo | `~/.cargo/`、`~/.cargo/git/`、`~/.cargo/registry/` |
| Carthage | `~/Carthage/`、`~/Library/Caches/org.carthage.CarthageKit/` |
| CocoaPods | `~/Library/Caches/CocoaPods/`、`~/.cocoapods/repos/` |
| Composer | `~/.composer/cache/` |
| Conda | `~/.conda/`、`~/anaconda3/`、`~/miniconda3/` |
| Cursor | `~/Library/Application Support/Cursor/` 及其 `Cache`、`GPUCache`、`CachedConfigurations`、`CachedData`、`CachedExtensionVSIXs`、`CachedExtensions`、`CachedProfilesData`、`Code Cache`、`User`；`~/.cursor/`、`~/.cursor/extensions/` |
| Deno | `~/Library/Caches/deno` |
| Go | `~/go/bin/`、`~/go/pkg/mod/` |
| Gradle | `~/.gradle/caches/`、`~/.gradle/wrapper/` |
| Haskell Stack | `~/.stack/`、`~/.stack/global-project/`、`~/.stack/snapshots/` |
| IntelliJ IDEA | `~/Library/Application Support/JetBrains/`、`~/Library/Caches/JetBrains/`、`~/Library/Logs/JetBrains/` |
| Maven | `~/.m2/` |
| Nix | `/nix/store/`、`~/.cache/nix/` |
| npm 等 | `/usr/local/lib/node_modules/`、`~/.nvm/versions/node/*/`、`~/.npm/`、`~/.nvm/`、`~/Library/pnpm/store`、`~/.bun/install/cache` |
| Pip | `~/Library/Caches/pip/` |
| Poetry | `~/Library/Caches/pypoetry/`、`~/Library/Application Support/pypoetry/` |
| Pub/Flutter | `~/.pub-cache/`、`~/Library/Caches/flutter_engine/` |
| Pyenv | `~/.pyenv/`、`~/.pyenv/cache/` |
| Ruby Gems | `~/.gem/`、`~/.gem/ruby/*/` |
| Swift | `~/.swiftpm/` |
| uv | `~/.cache/uv/`、`~/.config/uv/`、`~/.local/share/uv/` |
| VS Code | `~/Library/Application Support/Code/` 及同上 9 个子目录；`~/.vscode/`、`~/.vscode/extensions/`、`~/.vscode/cli/` |
| Xcode | `~/Library/Caches/com.apple.dt.xcodebuild/`、`~/Library/Caches/com.apple.dt.Xcode.sourcecontrol.Git/`、`~/Library/Developer/CoreSimulator/Devices/`、`~/Library/Developer/DeveloperDiskImages/`、`~/Library/Developer/Xcode/{Archives, DerivedData, DocumentationCache, iOS DeviceSupport, tvOS DeviceSupport, watchOS DeviceSupport, macOS DeviceSupport, UserData}/` |
| Yarn | `~/.cache/yarn/`、`~/.yarn-cache/`、`~/.yarn/global/` |
| Zed | `~/.config/zed/`、`~/Library/Caches/Zed/`、`~/Library/Application Support/Zed/`、`~/Library/Application Support/Zed/node/cache/` |

- 未覆盖：Docker、`~/.rustup`、NuGet/.NET、Bazel、Kotlin/Konan、Unity、Flutter SDK 本体（Homebrew 有单独页面）。
- 展示：不存在或为空（只有 `.DS_Store`）的路径隐藏；父子目录分别列出；**缓存、安装目录和用户数据混在一起不分级**（`~/.cargo/`、`~/anaconda3/`、`/nix/store/`、`Code/User`、`Xcode/Archives`、`Xcode/UserData`）——这是我们要避免的。
- 删除：每行有“删除文件夹”和“删除内容”，单行操作**不确认**；批量操作有确认；**默认不勾选**；全部进废纸篓。
- 附加：VS Code/Cursor/Zed “Workspace Storage 清理”：扫 `…/User/workspaceStorage/*/workspace.json`，若其中 `folder`（`file://` URL）已不存在，则该 workspace 目录可删（Zed 误扫了 Cursor 路径）。Pip 包管理：`python -m pip list --format=json`，卸载 `python -m pip uninstall -y <pkg>`（永久）。

#### 4.2.4 其它清理功能

- **Lipo 瘦身**（`Logic/Lipo.swift`）：扫描整个 bundle（dylib/so/bundle 及 `.appex`/`.xpc`/`.framework` 内部，按 Mach-O 魔数识别），只处理 FAT（`0xcafebabe`），保留本机架构切片并**原地覆盖写入**；**无备份、无重签名**（仓库里没有任何 `codesign` 调用），依赖每个切片自带签名；有 helper 时以 root 执行；运行中的 App 先请求退出；可排除 App、隐藏 0% 节省项、可选 ≥1MB 过滤；默认不勾选；一次性警告“部分 App 可能无法启动”。
- **多语言 .lproj 清理**（`Logic/Logic.swift`）：查找 `Contents/{Resources,PlugIns,Frameworks}` 下的 `*.lproj`，**永不删 `Base.lproj`**；保留与系统语言完全匹配或基础语言匹配的项；若没有任何首选语言则保留 `en*`；手动模式不预选；移入废纸篓，**不重签名**。
- **PKG 管理**（`Views/PackageView.swift`、`Logic/PKG/PKGManager.swift`）：私有 PackageKit `PKReceipt.receiptsOnVolume("/")` 列出回执，隐藏 `com.apple.*`；读 BOM 得到文件清单（.app 内部折叠为 .app），隐藏系统父目录（`/Applications`、`/Library` 及标准子目录、`/System`、`/usr…`、`/var…`、`/private…`、`/etc`、`/tmp`、`/opt…`、`/Library/Extensions`、`/Library/Audio…`、`/Library/Components`），**所有文件默认勾选**，删后再把 `/var/db/receipts/<id>.bom/.plist` 移入废纸篓；“Forget”在 BOM 中的 .app 仍存在于 `/Applications`、`/System/Applications`、`~/Applications` 时拒绝执行；同样**不调用 `pkgutil --forget`**。
- **文件搜索**：名称（包含/不包含/前缀/后缀/等于/正则）、扩展名、大小、创建/修改时间、类型、Finder 标签、Finder 注释；默认根卷 `/`、包含子目录、不含隐藏文件、排除系统目录（`System, private, usr, bin, sbin, cores, dev, etc`）；删除进废纸篓，支持 ⌘Z。
- **Homebrew 维护**（`Logic/Brew/HomebrewController.swift`）：“Cleanup”= 自行模拟 `brew cleanup --prune=all` 并移入废纸篓：`~/Library/Caches/Homebrew/downloads/*`，`~/Library/Caches/Homebrew/` 下 `Cask, api-source, gh-actions-artifact, cargo_cache, go_cache, go_mod_cache, glide_home, java_cache, npm_cache, pip_cache, gclient_cache`、除 `.cleaned` 外的顶层文件、名字含 `--` 的顶层目录，以及 `~/Library/Logs/Homebrew/*`；随后后台执行 `brew autoremove`；**并不直接调用 `brew cleanup`**。可选定时任务（`~/Library/LaunchAgents/com.alienator88.Pearcleaner.homebrew-autoupdate.plist`）的清理步骤为 `brew autoremove; brew cleanup --scrub --prune=all`（默认关）。
- 插件页：音频插件（`~/Library/Audio/Plug-Ins` 与 `/Library/Audio/Plug-Ins` 的 Components、HAL、MAS、VST、VST3、CLAP 及 Avid/Digidesign）、`.prefPane`、`.qlgenerator`、`.saver`、`.plugin`/`.webplugin`、`.colorPicker`、用户字体（ttf/otf/dfont/ttc）、`.dictionary`、`.action`/`.workflow`、`.safariextz`/`.appex`、`.mdimporter`、`.service`、Motion 模板、输入法等；删除进废纸篓。
- App Store 重置：**永久删除** App Store 下载缓存目录（`CKDownloadDirectory`）。

#### 4.2.5 安全与 UX

- **删除机制**：所有功能统一走 `FileManagerUndo.deleteFiles`：拼一条 shell 命令 `mkdir -p "~/.Trash/<名称>_<yyyy-MM-dd_HH-mm-ss>"; mv "<src>" "<dst>"; …`——**总是进废纸篓，没有“永久删除”设置**（例外：pip 卸载、brew uninstall/zap/autoremove、App Store 缓存重置、launchctl remove、lipo 原地瘦身）。路径只做朴素引号包裹且可能由 root shell 执行 → 路径含 `"`、`$`、反引号时有注入风险；`mv` 绕过 Finder 废纸篓元数据，**Finder 的“放回原处”不可用**（推断）。
- **撤销**：⌘Z（NSUndoManager 把文件移回并 `rmdir` 废纸篓里的打包目录）；持久历史记录最近 10 次操作（`~/Library/Application Support/Pearcleaner/UndoHistory.json`），废纸篓里对应目录消失后条目作废。
- **权限提升**：优先使用 `SMAppService.daemon` 注册的特权 helper（`com.alienator88.Pearcleaner.PearcleanerHelper`，需用户在“登录项”中批准；只接受与自身签名证书相同的调用方；暴露 `runCommand`(bash -c)、`runThinning`、`runBundleThinning`）；未安装 helper 时退回已废弃的 `AuthorizationExecuteWithPrivileges`（每批弹一次管理员密码框）；helper 异常时最后手段执行 `sfltool resetbtm`。
- **硬拦截路径**（仅精确匹配）：`/`、`/Applications`、`/Library`、`/System`、`/usr`、`/bin`、`/sbin`、`/etc`、`/var`、`/private`、`/opt`、Home 目录、配置的 App 文件夹。卸载前清除 `uchg` 不可变标志。
- **运行中 App**：`NSRunningApplication.terminate()` 结束**相同 bundle id** 的进程；无提示、不等待、不强杀，不同 bundle id 的 helper 进程不管。
- **完全磁盘访问（FDA）**：启动时（及点“重试”）检测对 `~/Library/Containers/com.apple.stocks`、`~/Library/Safari`、`~/Library/Mail` 的读权限（`access(R_OK)` + 列目录，2 次、间隔 100ms）；**不是硬门槛**：工具栏红色 “Permissions Missing” 徽标 + 底部浮层，按钮打开 `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`；扫描时静默跳过不可读目录。
- **Sentinel**（默认关）：`SMAppService.agent` 注册常驻代理，用 FSEvents 监视 `~/.Trash`，有 `.app` 被拖入废纸篓时打开 `pear://openApp?path=…`，展示该 App 残留（默认全选），仍需用户点击删除。
- **确认与默认勾选**：`settings.general.confirmAlert` 默认 **false**（卸载和孤儿删除不再二次确认）；一次性警告：App 文件列表、孤儿、Lipo。默认全选：App 残留、PKG 卸载文件；默认不选：孤儿、开发环境、Lipo、插件、手动语言清理。
- **受保护 App**：App 列表跳过路径含 `/Applications/Safari`、`/Applications/Utilities`、`Pearcleaner` 的 .app 以及符号链接 .app；`/System/Applications` 不在默认 App 文件夹中。但拖放、深链接、Finder 扩展、Sentinel、CLI **不做此检查**。
- **符号链接**：App 发现不跟随符号链接；残留扫描**会跟随**符号链接目录（命中的是链接本身则只移动链接）。
- **阈值**：无任何“按时间”规则；大小只有 Lipo 的 1MB 可选过滤；大小统计用**逻辑大小**而非磁盘占用。
- **CLI `pear`**：`list`、`list-orphaned`、`uninstall`、`uninstall-all`、`remove-orphaned`（不经审阅全删）、`helper`；CLI 模式下孤儿判断时已安装 App 列表为空（bug），因此 `remove-orphaned` 危险。

### 4.3 Mole（tw93/Mole CLI `mo`）

源码：https://github.com/tw93/Mole/tree/729d13c1974088a28cc8b4f170944911b687df1a （V1.76.0）。约 4.3 万行 Bash + Go（`cmd/analyze`）。**规则最全、安全工程最重**的开源实现，且有一份持续更新的安全审计文档 https://github.com/tw93/Mole/blob/main/SECURITY_AUDIT.md 。下文 `lib/clean/*.sh` 等路径均相对仓库根目录。**具体可清理路径全部并入第 5 章总表（来源标记 M）**，本节只讲机制。

#### 4.3.1 命令与删除语义

| 命令 | 作用 | 删除方式 | 默认勾选 |
|---|---|---|---|
| `mo clean` | 深度清理（15 个分区依次执行） | **永久 `rm -rf`**（不进废纸篓） | 无分类选择（`--select/--categories` 已移除），规则全部执行；靠守卫和白名单控制 |
| `mo uninstall` | 卸载 App + 残留 | **默认进废纸篓**，`--permanent` 才永久；进废纸篓失败时拒绝而不是降级为永久删除 | 见第 7 章 |
| `mo purge` | 项目构建产物 | 永久 | **只预选 >7 天未改动的**；近期/不确定的列出但不勾选 |
| `mo installer` | 安装包 | 永久 | **一个都不预选** |
| `mo analyze` | TUI 磁盘分析 | **总是进废纸篓**（`/usr/bin/trash` → `renameatx_np` 原子移动 → Finder AppleScript） | — |
| `mo slim` | 移除通用二进制的 Intel 切片 | 原件进废纸篓，换入瘦身后的副本 | — |
| `mo optimize` | 维护任务（少数会删文件） | 永久 | 全部执行，可按任务 id 加白 |

- 分区顺序：System（需 sudo）→ User essentials → App caches → Browsers → Cloud & Office（300s 预算）→ Developer tools → Apps & utilities → Virtualization → Application Support（通用 Chromium/Electron 清扫）→ App leftovers → Apple Silicon → Device backups & firmware → Time Machine → Large files（只报告）→ Project artifacts（只报告）。
- System 分区需要 sudo：已有 sudo 会话则沿用，否则提示 “Enter 继续 / Space 跳过”（支持 Touch ID：`mo touchid` 往 `/etc/pam.d/sudo_local` 写入 `pam_tid.so`）；非交互和 dry-run 只有在 sudo 已缓存时才包含 System 分区。**Mole 拒绝以 root 身份运行**。
- `--dry-run` 把预览写到 `~/.config/mole/clean-list.txt`，dry-run 时不执行任何 owner 命令（`brew`/`npm` 等）。操作日志：`~/Library/Logs/mole/operations.log`（REMOVED/SKIPPED/FAILED，5MB 轮转）、`deletions.log`（TSV：时间、模式、大小、状态、路径）；`mo history [--json]` 读取。

#### 4.3.2 年龄常量（`lib/core/base.sh`）

TEMP_FILE_AGE 7 天；ORPHAN_AGE 30 天；MAIL_DOWNLOADS_MIN 5120KB；MAIL_AGE 30 天；LOG_AGE 7 天；CRASH_REPORT_AGE 7 天；SAVED_STATE_AGE 30 天（仅 optimize）；GPU_CACHE_AGE 1 天；TM_BACKUP_SAFE 48 小时；单次最多删 500 个 `.DS_Store`。

#### 4.3.3 每个目标都要经过的检查链（这是最值得照搬的部分）

1. `should_protect_path`（保护规则，见第 6 章）→ 2. 用户白名单 → 3. 编译模型缓存检查（`com.apple.e5rt.e5bundlecache`，Apple 神经引擎编译产物，永不删）→ 4. 嵌套路径去重 → 5. `validate_path_for_deletion`：非空、绝对路径、无 `..`、无控制字符；叶子符号链接最多解析 40 跳且目标不能是关键路径；祖先符号链接解析后重跑保护检查（只能更严）；**活跃属主检查**；**SQLite 占用检查**；**未完成下载占用检查**；终端安全软件缓存拒绝；许可证缓存拒绝；`/private` 允许清单；关键根目录 → 6. 再查白名单 → 7. 拒绝属于其他用户的项 → 8. **重新校验 device/inode 身份**（防止扫描后被替换）→ 9. `rm -rf`（30s 超时）。
- **三态探测**：所有“是否在用”的探测都返回 在用 / 空闲 / 未知，**未知一律按在用处理（保留）**。
- **活跃属主（LO）**：对 `~/Library/Caches/<反向域名>/…`、`~/Library/Containers/<id>/Data/Library/Caches/…`、`~/Library/Group Containers/<id>/{Caches,Library/Caches}/…`，若 `ps` 进程表（含可执行路径）中出现该 bundle id（大小写不敏感；或 id 末段 ≥4 字符作为 token 且同一行还有另一段 ≥4 字符），就不删；容器还需 `lsof +D` 证明空闲。背景：删除被占用的 SQLite 缓存曾导致 Autodesk Fusion 的后台进程循环写已 unlink 的文件直到磁盘写满（issue #1390）。
- **SQLite 族**：`*.db`、`*.sqlite`、`*.sqlite3` 及其 `-wal`/`-shm`/`-journal` 作为一个整体用一次 `lsof` 探测，全部空闲才删；`lsof` 需能看到 root 进程（`lsof -F pu -p 1` 能看到 pid 1，否则尝试 `sudo -n lsof`），否则结果视为未知。
- **Chromium 系 App**：`~/Library/Application Support` 下 1–3 层内的 `SingletonLock`（`host-pid`）指向存活进程，或有进程使用 `--user-data-dir=<dir>`，即视为在用。
- **按 App 的进程守卫**：`pgrep -x 名称` / `pgrep -f "/Name.app/"`，删除前再查一次；在用的整族标记 “Skipped while active”。`mo clean` 从不退出任何 App（唯一会杀的进程是泄漏的无头自动化浏览器：父进程为 1、运行 ≥1 小时、命令行含 `playwright_chromiumdev_profile` / `puppeteer_dev_chrome_profile` 等）。
- **Service Worker 规则**：对 `<profile>/Service Worker/CacheStorage` 只删第 2 层 `<origin-hash>/<cache-id>`；`index.txt` 中的源站命中受保护域名（`docs.google.com`、`sheets.google.com`、`slides.google.com`、`drive.google.com`、`mail.google.com`、`github.com`、`gitlab.com`、`notion.so`、`figma.com`、`linear.app`、`excalidraw.com`、`capcut.com`、`photopea.com`、`pixlr.com`、`codepen.io`、`codesandbox.io`、`replit.com`、`stackblitz.com`）或 `index.txt` 不可读则保留；浏览器 `SingletonLock` 存活时整库跳过。**永不触碰** `Service Worker/ScriptCache`、`Service Worker/Database`、各种 `Extension*` 存储、Cookies、Login Data、History、Local Storage、IndexedDB、Preferences。
- 特权删除（`safe_sudo_remove`）拒绝符号链接；任何祖先目录可被用户改写（非 root 所有、组/其他可写、ACL 可写）时降级为用户态删除或拒绝。

#### 4.3.4 用户白名单（`~/.config/mole/whitelist`）

- 格式：每行一个绝对路径或 glob，`#` 注释，支持 `~`/`$HOME`；拒绝 `..`、控制字符、相对路径、`/`、`/System`、`/bin`、`/sbin`、`/usr/bin`、`/usr/sbin`、`/etc`、`/var/db`。**字面量条目同时保护其所有子孙和所有祖先**（父目录含白名单路径则整个跳过）；尾部 `*` 为可跨 `/` 的前缀匹配；`**` 跨段。
- **文件存在即替换默认白名单**，但安全白名单总是合并。默认白名单：`~/Library/Caches/ms-playwright`、`~/Library/Caches/camoufox*`、`~/Library/Caches/Cypress*`、`~/.gradle/caches/*`、`~/.gradle/daemon/*`、`~/.ollama/models/*`、Surge 两个目录、`~/Library/Caches/org.R-project.R/R/renv/*`、`~/Library/Caches/JetBrains*`、`~/Library/Caches/com.jetbrains.toolbox*`、`~/Library/Application Support/JetBrains*`、`~/Library/Caches/tealdeer/tldr-pages`、`~/Library/Caches/tlrc`、`~/Library/Caches/com.apple.finder`、`~/Library/Mobile Documents*`、哨兵 `FINDER_METADATA`（`._*`）与 `DS_STORE`。安全白名单（始终生效）：`~/Library/Caches/com.apple.FontRegistry*`、`~/Library/Caches/com.apple.spotlight*`、`~/Library/Caches/com.apple.Spotlight*`、`~/Library/Caches/CloudKit*`、`~/Library/Caches/kitty`、`~/Library/Caches/pypoetry/virtualenvs*`、`~/Library/Caches/pnpm/dlx*`、`~/Library/Caches/pdm/packages*`、`~/Library/Caches/pdm/plugins*`、`~/Library/Caches/llama.cpp`、`~/Library/Caches/Buzz`。
- `mo clean --whitelist` 是 68 个固定行 + 动态行的多选菜单（按 System / IDE / AI / 编译器 / 包管理器 / 浏览器 / 网络 / 容器分组），可直接作为我们“排除项设置”页的参考清单。

#### 4.3.5 其它命令要点

- **`mo purge`**：产物名单与证据规则见第 5.18 节；默认扫描根 `~/www ~/dev ~/Projects ~/GitHub ~/Code ~/Workspace ~/Repos ~/Development ~/Developer ~/.codex/worktrees ~/.claude/worktrees ~/.t3/worktrees`（配置文件 `~/.config/mole/purge_paths`，首次运行自动发现含项目标记的 `~/*/`，跳过 Dropbox/OneDrive/坚果云/iCloud 等同步目录）；深度 1–6；**Git 跟踪的文件、嵌套 `.git`、被进程占用/作为 cwd、被 LaunchAgent 引用的产物一律保护**；云同步路径须显式配置并打 `[cloud]` 标签。
- **`mo installer`**：`*.dmg`、`*.pkg`、`*.mpkg`、`*.iso`、`*.xip`，以及前 50 个条目中含 `.app/.pkg/.dmg/.xip` 的 `*.zip`；扫描 `~/Downloads`、`~/Desktop`、`~/Documents`、`~/Public`、`~/Library/Downloads`、`/Users/Shared`、`/Users/Shared/Downloads`、`~/Library/Caches/Homebrew`、`~/Library/Mobile Documents/com~apple~CloudDocs/Downloads`、`~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads`、`~/Library/Application Support/Telegram Desktop`、`~/Downloads/Telegram Desktop`（深度 2）；无年龄/大小规则，**不检查 DMG 是否仍挂载**；不预选；永久删除。
- **`mo slim`**（仅 Apple 芯片）：只处理 `/Applications`、`~/Applications` 下**用户自有、Developer ID 签名（含 10 位 Team ID）、`spctl` 通过**的 App；跳过 App Store（有 `Contents/_MASReceipt`）、`com.apple.*`、设为“使用 Rosetta 打开”的、运行中的、含他人所有文件的；不用 `lipo`，只抽取 arm64 切片，只处理主可执行文件或被 cdhash 密封的嵌套代码（跳过 `Resources`、`_CodeSignature`）；流程：原件 `codesign --verify --deep --strict` → `ditto --clone` 到暂存副本 → 瘦身 → 副本必须通过 `codesign --verify --deep --strict`、Team ID 不变、`spctl` 通过 → 原件进废纸篓、副本移入；**从不重签名**。
- **`mo analyze`**：概览行 Home（不含 `~/Library`）、User Library（不含 CloudStorage、Mobile Documents）、`/Applications`、`/Library`、本地可写 `/Volumes`；“洞察”行：iOS 备份、`~/Downloads` 中 90 天以上旧文件、`~/Library/Logs`、Homebrew 缓存、Xcode DerivedData/模拟器/Archives、Spotify PersistentCache、JetBrains 缓存、Docker Data、pip、uv、Gradle、CocoaPods、OrbStack；头部显示本地快照数量；**按分配块计大小，硬链接只计一次，完全共享块的 APFS 克隆只计一次（`ATTR_CMNEXT_CLONEID`），不跨设备**；Top 文件 = 最大 20 个 ≥1MiB 文件 + `mdfind "kMDItemFSSize >= 104857600"`；🧹 标记构建产物目录；超过 90 天未访问显示年龄提示；删除前确认 “Move to Trash: <name>, <size>”；拒绝删除 `/`、`/Applications`、`/Library`、`/System`、`/Users`、各 `/Users/<x>`、`~`、`~/Library`、`~/Documents`、`~/Desktop`、`~/Downloads`、`~/Pictures`、`~/Movies`、`~/Music`、`/Library` 与 `~/Library` 的直接子目录、Docker/OrbStack 状态、iCloud 容器、`/tmp` 中的会话 socket 等。
- **`mo optimize` 中会删文件的任务**：`saved_state_cleanup`（删除 30 天以上的 `*.savedState`）、`fix_broken_configs`（删除 `plutil -lint` 失败的 `~/Library/Preferences/*.plist` 与 ByHost，跳过 `com.apple.*`、`.GlobalPreferences*`、`loginwindow.plist`）、`sqlite_vacuum`（Mail Envelope Index、`~/Library/Messages/chat.db`、Safari History/TopSites，要求对应 App 未运行、≤100MB、≥5% 空闲页、完整性检查通过）、`quarantine_cleanup`、`notification_cleanup`（≥50MB 时删 30 天前通知）、`coreduet_cleanup`（`knowledgeC.db` ≥100MB 时删 90 天前记录）、`shared_file_list_repair`、`spotlight_index_optimize`（`sudo mdutil -E /`，仅接电源且探测慢时）、`periodic_maintenance`。**只有 `saved_state_cleanup` 和 `fix_broken_configs` 与磁盘空间相关，其余属于“优化”范畴，不建议纳入我们的范围。**
- **FDA**：探测 `~/Library/Safari/LocalStorage`、`~/Library/Mail/V10` 可列目录及 `~/Library/Messages/chat.db` 可读，任一成功=已授权，全部拒绝=未授权，都不存在=未知；未授权时只提示“给终端授予完全磁盘访问”，不打开系统设置、不调用 `tccutil`；首次运行对 `~/Library/{Caches,Logs,Application Support,Containers}` 和 `~/.cache` 各 `find -maxdepth 1` 一次以触发系统授权弹窗；无 FDA 时跳过废纸篓、不统计容器大小（避免“访问其他 App 数据”弹窗）。

#### 4.3.6 Mole 自己踩过的坑（来自 issue，均已修复，可作为我们的测试用例）

- #2039：dry-run 时 Xcode 在运行所以跳过了 Xcode 数据，两分钟后真跑时 Xcode 已退出，删掉了预览里没出现的约 48GB → **预览必须与实际执行一致**（或执行时只删预览过的条目）。
- #1689：删除了 `DiagnosticReports` 目录本身，沙盒内的 `osanalyticshelper` 无法重建，崩溃报告丢失 → **只删目录内容，不删系统/App 创建的目录本身**。
- #1594：删掉了 Homebrew 正在下载的 `.incomplete` 和 `.lock` → 下载类文件需 `lsof` 证明空闲。
- #158：`sudo` 清理后 `~/.cache`、`~/.zsh_sessions` 被以 root 身份重建，zsh 卡死 → **特权进程绝不能在用户目录下创建文件/目录**。
- #269：清 JetBrains 缓存导致 GoLand 每次都重建索引 → JetBrains 缓存进默认白名单。
- #567 / #1590：把用户自己写的 LaunchAgent、正在运行的代理客户端数据当成孤儿删除 → 孤儿判定要求“程序路径确实不存在 + 无任何已安装证据 + 30 天未动 + Spotlight 也查不到”。
- #823：永久删除了 `~/.claude` 的记忆文件 → AI 工具状态目录进保护名单。
- #1848：把 purgeable 当成可用空间，显示 229GB 可用而 `df` 只有 177GiB；以及读取容量时未清缓存导致“释放 0 字节” → 见第 9.5 节。

---

## 5. 可清理路径总表（规则候选，按类别合并三家开源 + 闭源公开资料）

**图例**
- 来源：**L**=Lemon，**P**=Pearcleaner，**M**=Mole，**C**=CleanMyMac（官方文档），**CC**=CleanMyMac CLI，**B**=BuhoCleaner，**D**=DevCleaner，**N**=npkill，**K**=kondo，**实测**=第 10 章本机观察。括号内为该工具的默认行为：默认=默认勾选/默认执行，不选=列出但不勾选，提示=只报告大小不删除，保护=该工具明确拒绝删除。
- 建议级别（给我们的 App）：**A**=默认勾选（可再生缓存；须满足“属主 App 未运行”等守卫）；**B**=列出但默认不勾选（可再生但代价高，或可能含用户数据，需用户确认）；**C**=只展示大小 + 引导到官方工具/命令（不直接删文件）；**X**=永不删除（加入保护名单）。
- 通配：`<id>`=bundle id，`<uid>`/`<wxid>`/`<hash>`=账号或哈希目录，`*`=单段通配，`**`=多段。“删内容”=保留目录本身只删子项（推荐默认做法，见 Mole #1689）。

### 5.1 系统级缓存与日志（需管理员权限 / 特权 Helper）

| 路径 / 规则 | 来源（默认） | 建议 | 注意 |
|---|---|---|---|
| `/Library/Caches/*` | L：直接子项整体删（默认），排除 `com.apple.Spotlight`、含 `Desktop Pictures`/`ColorSync`/`Aerial`；M：仅 `*.cache`/`*.tmp`/`*.log` 文件、>7 天、深度 5、**目录不删**（默认）；C：System Cache Files（默认） | A（按 Mole 的文件级+7 天做法） | 该目录为 sticky 权限，子目录多属系统守护进程；整目录删除风险高；`/Library/Caches/com.apple.iconservices.store` Mole 列出但因 `com.apple.*` 保护实际不删 |
| `/Library/Logs/*`（不含 `DiagnosticReports`） | L：>10000 字节的直接子项（默认）；C：System Log Files（默认） | A（>7 天的日志文件） | |
| `/Library/Logs/DiagnosticReports/*` | L：整体（默认）；M：文件 >7 天（默认） | A（>7 天，删内容不删目录） | |
| `/Library/Logs/Adobe/*`、`/Library/Logs/CreativeCloud/*`、`/Library/Logs/adobegc.log` | M：>7 天（默认） | A | |
| `/private/var/log/*` | L：>10KB 且匹配 `.+\.out` / `.+\.log\..+` / `*log`（默认）；`/private/var/log/cups/` 的 `access.log*`/`page.log*`/`error.log*`；`/private/var/log/asl/`、`/private/var/log/DiagnosticMessages/` 整体；M：`*.log`、`*.gz`、`*.asl`，深度 3，>7 天（默认） | A（>7 天） | |
| `/private/var/db/diagnostics`（统一日志库） | L：整体（默认）；M：文件 >7 天（默认） | **X** | logd 自行轮转；删除即丢失诊断历史；Oakley：“Never interfere with logs stored in /var/db/diagnostics” |
| `/private/var/db/DiagnosticPipeline`、`/private/var/db/powerlog`（**除** `Library/PerfPowerTelemetry/<store>/Current*` 及其 `-wal`/`-shm`）、`/private/var/db/reportmemoryexception/MemoryLimitViolations` | M：>7 天 / >30 天（默认） | B | 系统数据库目录，收益小 |
| `/private/var/folders/*/*/C/*/{com.apple.gpuarchiver,com.apple.metal,com.apple.metalfe}` | M：1 天内无修改则整目录删（默认） | A | GPU/Metal 着色器缓存，可再生；跳过终端安全软件 id |
| Chromium 代码签名克隆：`/private/var/folders/*/*/X/<id>.code_sign_clone/code_sign_clone.XXXXXX`（id ∈ Chrome/Beta/Dev/Canary、Chromium、Helium、Brave 各渠道、Edge、Ego） | M：对应浏览器未运行、克隆内恰有一个 `.app`、`Info.plist` 一致、可执行文件未被打开（默认） | A | 这是 **APFS 克隆**，`du` 可显示上百 GB 但实际释放可能只有几 GB（见 9.4），大小要标“不确定” |
| `/private/var/folders/*/*/T/**/com.apple.idleassetsd/**/CFNetworkDownload_*.tmp` | M：>60 分钟（默认） | A | 中断的 Aerial 壁纸下载 |
| `/Applications/Install macOS*.app` | M：≥14 天、`/Library/Preferences/com.apple.SoftwareUpdate.plist` 无推荐更新、未运行、版本 ≠ 当前大版本、bundle id 为 `com.apple.InstallAssistant*`、Apple 签名校验通过（默认） | B | 用户可能要用它做启动盘 |
| `/Library/Developer/Xcode/DocumentationCache/DeveloperDocumentation*.index`（保留最新） | M（默认） | A | |
| `/Library/Developer/CoreSimulator/Caches/*` | M：无模拟器运行（默认） | A | |
| 模拟器运行时 `/Library/Developer/CoreSimulator/Profiles/Runtimes/*`、`/Library/Developer/CoreSimulator/Volumes/*/Library/Developer/CoreSimulator/Profiles/Runtimes/*`（镜像在 `/Library/Developer/CoreSimulator/Images`） | L：列出（不选），删除时调用 `xcrun simctl runtime delete <id>`；M：只提示“孤儿运行时” | B（只通过 `xcrun simctl runtime delete`，并轮询 `runtime list -j` 直到完成） | 直接删文件会让 CoreSimulator 状态错乱；属于“系统数据” |
| `/Library/Application Support/com.apple.idleassetsd/Customer`（Aerial 视频，可达约 20GB） | OnyX/Buho 文章 | C（引导到“壁纸/屏幕保护程序”设置） | Mole 保护 `com.apple.idleassetsd` |
| 孤儿系统服务：`/Library/LaunchDaemons/*.plist`、`/Library/LaunchAgents/*.plist`、`/Library/PrivilegedHelperTools/*` | M：程序绝对路径确实不存在、不在包管理器 bin 目录、无已安装 App 拥有该 label；helper 还需 Developer ID 签名且无 plist 引用（默认，sudo） | B | 判定规则见 5.21；永远跳过 `com.apple.*` 与安全/VPN/MDM 厂商（6.5） |
| `/Library/Updates`、`/macOS Install Data`、`/private/tmp`、`/private/var/tmp` | M：明确不清理 | X | |
| `/.DocumentRevisions-V100/` | L：被当作“Sketch 缓存数据”（不选） | **X** | 系统级“文档版本”库，所有 App 共用 |

### 5.2 用户缓存、日志、临时文件

| 路径 / 规则 | 来源（默认） | 建议 | 注意 |
|---|---|---|---|
| `~/Library/Caches/*`（每个顶层子项） | M：**任意年龄整体删除**（默认；排除 `Google`、`mbx`、`Homebrew`、`com.ardia.browser`、`typescript`/`TypeScript`、Deno 根、`$CARGO_HOME`/`$RUSTUP_HOME`、含 UNIX socket 的、含 `com.apple.e5rt.e5bundlecache` 的、Chromium 在用的、以及第 6 章全部保护项；活跃属主守卫）；L：只取名字含 `.` 的并归属到已安装 App，归属不到的列为“残留缓存”；C：User Cache Files 按 App 分组（默认，**Gradle 除外**）；B：User Cache Files（默认） | A（按 App 分组展示；属主运行中跳过；套用第 6 章排除清单；删内容） | **不要整体清空 `~/Library/Caches`**；名为 Caches 的目录可能存用户数据（QQ/企业微信收到的文件、Podcasts 下载、Spotify 离线曲库）；JetBrains 缓存含 Local History |
| `~/Library/Containers/*/Data/Library/Caches/*` | M：每个容器，活跃属主 + `lsof +D`（默认）；L：同样枚举 | A | macOS 27 起访问其他开发团队的容器**默认被拒绝**（需用户在“隐私与安全性”中授权或 FDA），见 9.6 |
| `~/Library/Group Containers/<id>/{Logs,Library/Logs}/*` | M：所有非 Apple id（默认） | A | |
| `~/Library/Group Containers/<id>/{tmp,Library/tmp,Caches,Library/Caches}/*` | M：非保护 id，活跃属主 + lsof；同名容器含 Safari 扩展则整组跳过（默认） | A | 跳过 `com.apple.*`、`group.com.apple.*`、`systemgroup.com.apple.*` |
| `~/Library/Logs/*`（不含 `DiagnosticReports`） | M：任意年龄整体（默认）；C：User Log Files（默认） | A（建议 >7 天） | 保护 `~/Library/Logs/com.openai.codex` 等 AI 状态日志 |
| `~/Library/Logs/DiagnosticReports/*`、`~/Library/DiagnosticReports/*` | M：任意年龄（默认） | A（>7 天，删内容） | |
| `~/Library/Application Support/CrashReporter/*` | M：文件 >30 天（默认） | A | |
| `~/Library/Saved Application State/*.savedState` | M clean：任意年龄、**无运行检查**（默认）；M optimize：>30 天 | B（或 A：>30 天且对应 App 未运行） | 删除会丢失窗口恢复状态 |
| `$(getconf DARWIN_USER_CACHE_DIR)/*`（`/private/var/folders/xx/yyyy/C/*`） | L：直销版枚举，排除 `com.apple.dock*`、`com.apple.appstore`、`com.apple.FontRegistry`、`com.apple.LaunchServices-*`、`com.apple.Safari`、`com.apple.IconServices`、`com.microsoft.*`；P：作为残留搜索位置 | B（只做按 App 归属的残留） | 系统组件大量使用，不建议通扫 |
| Apple 组件缓存：`~/Library/Caches/com.apple.WebKit.Networking/*`、`~/Library/Caches/Quick Look/*`、`~/Library/IdentityCaches/*`、`~/Library/Suggestions/*`、`~/Library/Application Support/AddressBook/Sources/*/Photos.cache`、`~/Library/Caches/com.apple.helpd/*`、`~/Library/Caches/GeoServices/*`、`~/Library/Caches/com.apple.AppleMediaServices/*`、`~/Library/Caches/com.apple.duetexpertd/*`、`~/Library/Caches/com.apple.parsecd/*`、`~/Library/Caches/com.apple.python/*` | M：删内容，活跃属主，`.db` 须未打开（默认） | B | 收益小、可能触发系统服务重建 |
| `~/Library/Containers/{com.apple.mediaanalysisd,com.apple.AppStore,com.apple.stocks,com.apple.AvatarUI.AvatarPickerMemojiPicker,com.apple.AMPArtworkAgent,com.apple.CoreDevice.CoreDeviceService,com.apple.NeptuneOneExtension}/Data/Library/Caches/*` | M（默认） | B | |
| `~/Library/Containers/{com.apple.mediaanalysisd,com.apple.configurator.xpc.InternetService,com.apple.wallpaper.extension.aerials,com.apple.geod,com.apple.AppleMediaServicesUI.UtilityExtension}/Data/tmp/*` | M（默认） | A | |
| `~/Library/Containers/com.apple.wallpaper.agent/Data/Library/Caches/com.apple.wallpaper.caches/extension-com.apple.wallpaper.extension.*/<64hex>-<W>-<H>-<n>-<hex>.bmp` | M：>7 天，每个分辨率保留最新一张，每次最多 50 张（默认） | A | |
| `~/Library/Group Containers/group.com.apple.coreservices.useractivityd/shared-pasteboard/*` | M：>60 分钟（默认） | A | 接力（Handoff）剪贴板残留 |
| `~/Library/Messages/StickerCache/*`、`~/Library/Messages/Caches/Previews/Attachments/*`、`~/Library/Messages/Caches/Previews/StickerCache/*` | M：需 FDA（默认） | B | 信息附件本体永不触碰 |
| `.DS_Store`（`~` 下深度 5，跳过 MobileSync、`~/Library/Developer`、`.Trash`、`node_modules`、`.git`、`~/Library/Caches`；每次 ≤500 个） | M：默认关（白名单哨兵 `DS_STORE`） | B（默认关） | 几乎不省空间 |
| `~/Library/Caches/com.apple.appstoreagent` | L：排除 | X | 注释：macOS 15 清理后 App Store 无法显示待更新列表 |
| 任何以 `com.apple.e5rt.e5bundlecache` 结尾或直接包含它的目录 | M：保护 | X | Apple 神经引擎编译模型缓存 |

### 5.3 废纸篓、下载、外接卷

| 路径 / 规则 | 来源（默认） | 建议 | 注意 |
|---|---|---|---|
| `~/.Trash/*`（含隐藏文件） | L：不选；M：**默认永久清空**（无 FDA 时跳过）；C：Trash Bins（默认，含外接盘与本地邮件废纸篓）；B：Trash Can | B（展示总量，确认后清空） | 需 FDA；Photos“最近删除”、Mail 废纸篓需在各 App 内处理 |
| `/Volumes/<vol>/.Trashes/<uid>/` | C（默认） | B | Mole 从不清空外接卷 `.Trashes` |
| `~/Downloads/*` | L：整个下载目录（不选）；C：My Clutter › Downloads（按来源 App 分组，不选）；M analyze：90 天以上旧文件提示 | B（按“下载来源/最后打开时间”筛） | 用户数据 |
| `~/Downloads/*.download`、`*.crdownload`、`*.part`（顶层） | M：`lsof` 证明未打开才删（默认） | A | 浏览器未完成下载 |
| 外接卷 `<vol>/.TemporaryItems`；`<vol>/**/._*`；`<vol>/**/.DS_Store` | M `--external`：前者默认，后两者需开启 | B | 只对非内置、非网络卷；跳过 `.Trashes`、`.Spotlight-V100`、`.fseventsd`、`.DocumentRevisions-V100` |

### 5.4 浏览器（按浏览器）

通用原则（三家共识）：只删 HTTP Cache / Code Cache / GPU 与着色器缓存 / Service Worker CacheStorage；**永不删** Cookies、Login Data、History、Local Storage、IndexedDB、Extensions、Preferences、`Service Worker/ScriptCache`、`Service Worker/Database`、`*/Local Extension Settings`、`*/Sync Extension Settings`、`*/Managed Extension Settings`、`*/Extension State`、`*/Extension Rules`、`*/Extension Scripts`；浏览器运行中跳过（Mole 用 `pgrep` + Chromium `SingletonLock`；CleanMyMac 征得同意后退出并在清理后重开）。

| 浏览器 | 路径 | 来源（默认） | 建议 |
|---|---|---|---|
| Safari | `~/Library/Caches/com.apple.Safari/*`、`~/Library/Caches/Metadata/Safari/*`、`~/Library/Containers/com.apple.Safari.CacheDeleteExtension/*`、`~/Library/Caches/com.apple.Safari.SafeBrowsing/*`、`~/Library/Caches/com.apple.safaridavclient/*` | L（默认）；M：仅 `~/Library/Caches/com.apple.Safari/*`（活跃属主） | A（Safari 未运行） |
| Safari（新位置） | `~/Library/Containers/com.apple.Safari/Data/Library/Caches/com.apple.Safari/WebKitCache` | 文献 | A（需 FDA；macOS 27 XProtect 可能限制） |
| Chrome HTTP 缓存 | `~/Library/Caches/Google/Chrome/<Profile>/{Cache,Code Cache}` | L：只有 `Default/Cache`（默认）；M：`~/Library/Caches/Google/Chrome/*`（Chrome 未运行） | A（覆盖所有 profile） |
| Chrome profile 内缓存 | `~/Library/Application Support/Google/Chrome/<Profile>/{Application Cache,Code Cache,GPUCache,DawnCache,GrShaderCache,GraphiteDawnCache}/*`；全局 `…/Google/Chrome/{component_crx_cache,ShaderCache,GrShaderCache,GraphiteDawnCache,Crashpad/completed}/*` | M（默认） | A |
| Chrome 端侧 AI 模型 | `…/Google/Chrome/{OptGuideOnDeviceModel,OptGuideOnDeviceClassifierModel,optimization_guide_model_store}/*` | M（默认，常达数 GB） | B（Chrome 会重新下载） |
| Chrome Service Worker | `…/Google/Chrome/<Profile>/Service Worker/CacheStorage`（只删 `<origin-hash>/<cache-id>`） | M：Service Worker 规则（默认，保护域名除外） | B（可能含网站离线数据） |
| Google 更新器 | `~/Library/Application Support/Google/GoogleUpdater/crx_cache/*`、`…/GoogleUpdater/*.old` | M（默认） | A |
| Chrome/Edge/Brave 旧框架版本 | `{/Applications,~/Applications}/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/<v>`（Edge/Brave 同理） | M：保留 `Current` 指向的版本及更新的暂存版本，浏览器未运行（默认） | B（修改 App 包，需特权） |
| Chromium | `~/Library/Caches/Chromium/*` | M（默认） | A |
| Edge | `~/Library/Caches/Microsoft Edge/Default/Cache/`（L 默认）、`~/Library/Caches/com.microsoft.edgemac/*`（M）；`~/Library/Application Support/Microsoft/EdgeUpdater/apps/msedge-stable/<旧版本>`（M：比已安装版本旧的才删） | L、M | A |
| Brave | `~/Library/Caches/BraveSoftware/Brave-Browser/*`；`~/Library/Application Support/BraveSoftware/Brave-Browser/*/{Application Cache,Code Cache,GPUCache,DawnCache,GrShaderCache,GraphiteDawnCache}/*`；`…/Brave-Browser/{component_crx_cache,ShaderCache,GrShaderCache,GraphiteDawnCache,Crashpad/completed}/*`；Service Worker | M（默认） | A（SW 为 B） |
| Firefox | `~/Library/Caches/Firefox/*`（含 `Profiles/*/cache2`）；`~/Library/Application Support/Firefox/Profiles/*/cache2/*` | L（默认）；M（Firefox 未运行） | A（Firefox 运行时删除会导致其在重启前不再缓存，bug 1047940） |
| Arc | `~/Library/Caches/company.thebrowser.Browser/*`；`~/Library/Application Support/Arc/User Data/*/{Code Cache,GPUCache,DawnCache,GrShaderCache,GraphiteDawnCache}/*`；`…/Arc/User Data/{ShaderCache,GrShaderCache,GraphiteDawnCache,component_crx_cache,extensions_crx_cache,Crashpad/completed}/*`（旧布局 `…/Arc/*/…` 同理）；SW | M（默认） | A |
| Dia | `~/Library/Caches/company.thebrowser.dia/*`；`~/Library/Caches/Dia/User Data/*/{Cache,Code Cache}/*`；`~/Library/Application Support/Dia/User Data/{GraphiteDawnCache,GPUPersistentCache,component_crx_cache,extensions_crx_cache}/*`；`…/Dia/User Data/*/{DawnGraphiteCache,DawnWebGPUCache,GPUCache}/*`；SW | M（默认） | A |
| Opera | ≤12：`~/Library/Caches/Opera/`、`~/Library/Application Support/Opera/application_cache`；≥13：`~/Library/Application Support/com.operasoftware.Opera/GPUCache`、`~/Library/Caches/com.operasoftware.Opera/*` | L（按版本，默认）；M：`~/Library/Caches/com.operasoftware.Opera/*` | A（Opera GX 无专门规则） |
| Vivaldi | `~/Library/Caches/com.vivaldi.Vivaldi/*`；`~/Library/Application Support/Vivaldi/*/{Code Cache,GPUCache,DawnCache,GrShaderCache,GraphiteDawnCache}/*`；`…/Vivaldi/{ShaderCache,GrShaderCache,GraphiteDawnCache,Crashpad/completed}/*`；SW | M（默认） | A |
| QQ 浏览器 | 旧版 `~/Library/Caches/QQBrowser2/Default/Cache/`（L 默认）；新版 `~/Library/Caches/com.tencent.QQBrowser3/*`、`~/Library/Application Support/QQBrowser3/*/{Code Cache,GPUCache}/*`、`…/QQBrowser3/{ShaderCache,GrShaderCache,GraphiteDawnCache,component_crx_cache,Crashpad/completed}/*`（M 默认） | L、M | A |
| 其它 | Yandex `~/Library/Caches/Yandex/YandexBrowser/*` 等；Helium `~/Library/Caches/net.imput.helium/*` 等；Ardia `~/Library/Caches/com.ardia.browser/Chromium/{Default,Profile *}/{Cache,Code Cache}/*` 等；Comet `~/Library/Caches/Comet/*`；Orion `~/Library/Caches/com.kagi.kagimacOS/*`；Zen `~/Library/Caches/zen/*`；BrowserOS `~/Library/Caches/BrowserOS/*/{Cache,Code Cache}/*` 等 | M（默认） | A |
| 无专门规则 | Chrome Beta/Dev/Canary、Opera GX、搜狗、360、Waterfox、LibreWolf、Floorp、Tor、DuckDuckGo、Thorium | M：只被通用清扫覆盖 | 用 5.4 末的通用 Chromium 规则 |

**通用 Chromium/Electron 清扫**（M，默认；对国内大量 Electron 客户端很有用）：对每个 `~/Library/Application Support/<App>`，删 `{Code Cache,GPUCache,DawnCache,GrShaderCache,GraphiteDawnCache,DawnGraphiteCache,DawnWebGPUCache,Crashpad/completed}` 的内容；若该 App 目录含上述 Chromium 标记或 `Crashpad`，再删 `{Cache,CachedData}` 的内容；单个叶子超过 100 项时整目录删除；App 受保护、在白名单、名称命中保护规则或正在运行（`SingletonLock` / `--user-data-dir` 进程）则跳过。建议 A。

### 5.5 IM / 通讯 App

> 共识（Mole 与调研）：**默认只清日志和内嵌浏览器缓存**；聊天图片/视频/文件属于用户数据——微信官方隐私政策称聊天媒体在服务器上 120 小时后删除，Mac 上的副本往往是唯一副本——只能作为可选项（按账号、会话、月份筛选，提示风险），并优先提供“迁移到外置盘”（Lemon 文件搬家）。

| App | 路径 | 来源（默认） | 建议 | 注意 |
|---|---|---|---|---|
| 微信 4.x | `~/Library/Containers/com.tencent.xinWeChat/Data/Documents/app_data/log/*` | M（微信未运行，默认） | A | 进程名 WeChat、WeChatAppEx |
| 微信 4.x | `~/Library/Containers/com.tencent.xinWeChat/Data/.wxapplet/WMPF/*` | M（默认） | A | 小程序缓存 |
| 微信 4.x | `…/Data/Documents/app_data/radium/web/profiles/*/Cache/*`、`…/radium/web/profiles/*/Service Worker/CacheStorage/*` | M（默认） | A | 只限 profile 直接子项；拒绝符号链接 |
| 微信（沙盒外） | `~/Library/Caches/com.tencent.xinWeChat/*`（实测其中是 `org.sparkle-project.Sparkle/{Installation,Launcher}`，1.9GB） | M（活跃属主，默认）；L：**整体排除** | A（微信未运行且未在更新） | |
| 微信 4.x | `…/Documents/xwechat_files/<wxid>/cache/<YYYY-MM>/` | 调研：可再生（朋友圈/视频号缓存）；实测 0.7GB | B（按月份） | |
| 微信 4.x | `…/xwechat_files/<wxid>/temp/{head_image,ImageTemp,Ann}`、`…/xwechat_files/<wxid>/business/sns` | L：`temp/head_image` 作为“头像”项 | B | |
| 微信 4.x | `…/xwechat_files/<wxid>/msg/attach/<会话hash>/<YYYY-MM>/`（图片 `.dat`）、`msg/video/<YYYY-MM>/`、`msg/file/<YYYY-MM>/` | L：整目录列出（微信 4）；文件搬家支持 | B（用户数据，默认不选；按会话/月份；优先“搬家”） | 唯一副本风险；删除后聊天中显示“已过期或已被清理” |
| 微信 3.x | `~/Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/<版本>/<账号hash>/Message/MessageTemp/<会话hash>/{Image,Video,File,Audio}`（及 Avatar） | L：图片拆“90 天内/90 天前”（`find -mtime +90`，jpg/jpeg/png/gif） | B | 3→4 升级后旧数据可能翻倍；微信内置“历史版本冗余数据”清理 |
| 微信 | `xwechat_files/<wxid>/db_storage/`、`xwechat_files/all_users/`、`xwechat_files/Backup/<wxid>/`、`app_data/radium/users`、IndexedDB、WebStorage、群组容器 `~/Library/Group Containers/5A4RE8SF68.com.tencent.xinWeChat` | M：明确不碰 | **X** | 消息数据库 / 登录 / 迁移备份 |
| 企业微信 | `~/Library/Caches/com.tencent.WeWorkMac/*`；`~/Library/Containers/com.tencent.WeWorkMac/Data/Library/Application Support/WXWork/Log/*`；`…/Data/Documents/cefcache/<Default 或 wew_N>/{Service Worker/CacheStorage,Cache,Code Cache,GPUCache}/*` | M（进程 企业微信/WeCom/WXWork/WeComAgent/wecom-agent 均未运行，默认） | A | |
| 企业微信 | `…/Data/Documents/Profiles/<id>/Caches/{Images,Videos,Video_Thumbnail,Voices}`、`…/Caches/Files/<YYYY-MM>/<hash>/<文件>` | L：文件搬家（Images/Files/Videos） | B | **收到的工作文件就放在名为 Caches 的目录里** |
| 企业微信 | `Profiles/*/Messages1/`、cefcache 中的 cookies/登录、`Publishsys` | M：明确不碰 | X | |
| QQ | `~/Library/Caches/com.tencent.qq/*` | M（活跃属主，默认） | A | |
| QQ NT | `~/Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/nt_qq_<hash>/nt_data/{Pic,Video,File,Ptt,Emoji/emoji-recv}`；`nt_data/log` | L：文件搬家（Pic/File/Video） | B（log 为 A） | |
| QQ NT | `…/Application Support/QQ/{Cache,Code Cache}`；更新包 `…/Application Support/QQ/versions`（旧版本） | 调研（MangoDisk 规则） | A / B | |
| QQ 旧版 | `~/Library/Containers/com.tencent.qq/Data/Library/Caches/{Images,Files,Videos}`、`…/QQ/<QQ号>/FileRecv` | L：文件搬家 | B | 用户文件在 Caches 下 |
| QQ | `nt_qq_<hash>/nt_db/`、`~/Library/Group Containers/FN2V63AD2J.com.tencent`（腾讯系共享） | — | X | |
| 飞书 / Lark | `~/Library/Caches/LarkShell/*`（实测 4.4GB）、`~/Library/Caches/com.feishu.*/*`、`~/Library/Caches/com.electron.lark`、`~/Library/Caches/com.electron.lark.helper`、沙盒版 `~/Library/Containers/com.bytedance.macos.feishu/Data/Library/Caches/*` | M（Feishu/Lark 未运行，默认） | A | `com.electron.lark` 由飞书与 Lark 共用（Homebrew 两个 cask 都会 zap 它） |
| 飞书 / Lark | `~/Library/Application Support/{LarkShell,LarkInternational}/aha/users/*/profile_explorer/Service Worker/CacheStorage`、`…/iron/users/*/profile_main/Service Worker/CacheStorage`；沙盒版 `~/Library/Containers/com.bytedance.macos.feishu/Data/Library/Application Support/LarkShell/` 下同样两处 | M（默认；Mole 实测 27GB 且不会自动淘汰） | A（或 B：首次打开文档会慢） | 只取 CacheStorage；`profile_main` 其余是登录态 |
| 飞书 / Lark | `…/aha/users/*/profile_main/WebStorage/<n>/CacheStorage`、`…/aha/users/*/profile_main/Service Worker/CacheStorage` | **三家都未覆盖**；实测合计约 10.9GB | B | |
| 飞书 / Lark | `~/Library/Application Support/{LarkShell,LarkInternational}/update/update_downloading/*.{zip,dmg,pkg}` | M：≥3 天（默认） | A | 更新残留 |
| 飞书 / Lark | `~/Library/Application Support/LarkShell/sdk_storage/log/*`（`xlog`、`native-pc-sdk`、`netlog`…） | 实测 3.9GB | A（退出后） | 飞书官方排障会让用户备份此目录，可提示“导出日志” |
| 飞书 / Lark | `…/sdk_storage/<uid>/resources/{stickers,avatars,images,medias,files,audios,reaction,temp}` | 实测 2.4GB | B（`files` 可能含已下载文件） | |
| 飞书 / Lark | `sdk_storage/<uid>/` 下数据库（`messages.db`、`im.db`、`contact.db`、`search_v2_*.db`）、Cookies、Local Storage、IndexedDB、`persistent_storage*.db` | — | X | |
| 钉钉 | `~/Library/Caches/dd.work.exclusive4aliding/*`、`~/Library/Caches/com.alibaba.AliLang.osx/*`、`~/Library/Application Support/iDingTalk/log/*`、`~/Library/Application Support/iDingTalk/holmeslogs/*` | M（活跃属主，默认） | A | |
| 钉钉 | `~/Library/Caches/com.alibaba.DingTalkMac`、`~/Library/Caches/DingTalk`、`~/Library/WebKit/com.alibaba.DingTalkMac` | Homebrew zap 列表；L：`~/Library/Caches/com.alibaba.DingTalkMac` 排除 | B | |
| 钉钉 | `~/Library/Application Support/DingTalkMac/<数字>_v2/`（聊天记录与文件）、App Store 版容器 `~/Library/Containers/5ZSL2CJU2T.com.dingtalk.mac` | L：排除 | X | |
| Slack | `~/Library/Application Support/Slack/Cache/*`（+ 通用 Chromium 清扫） | M（Slack 未运行） | A | |
| Discord / Legcord / Vesktop | `~/Library/Application Support/discord/Cache/*`；`~/Library/Application Support/legcord/Cache/*`；`~/Library/Application Support/vesktop/sessionData/{Cache,Code Cache}/*`；Discord 旧版本目录 `~/Library/Application Support/discord/app-<旧版本>` | M（默认）；旧版本目录为实测 | A（旧版本 B） | 保留 `vencordFiles`、`Local Storage` |
| Teams | `~/Library/Caches/com.microsoft.teams2/*`；旧版 `~/Library/Application Support/Microsoft/Teams/{Cache,Application Cache,Code Cache,GPUCache,logs,tmp}/*` | M（默认） | A | 新版 Teams 官方“清缓存”是删整个容器（连日志一起） |
| Zoom / 腾讯会议 | `~/Library/Caches/us.zoom.xos/*`；`~/Library/Caches/com.tencent.meeting/*` | M（活跃属主，默认） | A | Zoom 录制在 `~/Documents/Zoom`，属用户数据 |
| Telegram / WhatsApp / Skype | `~/Library/Caches/ru.keepcoder.Telegram/*`；`~/Library/Caches/net.whatsapp.WhatsApp/*`；`~/Library/Caches/com.skype.skype/*` | M（默认） | A | |
| Telegram 媒体缓存 | `~/Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram/stable/account-<id>/postbox/media`、`…/stable/accounts-metadata/media/{cache,short-cache,cache-storage}`、`stable/logs`、`stable/temp` | 实测 | C（Telegram 设置 › 数据与存储 自带清理）；`postbox/db` 为 X | |
| Notion | `~/Library/Caches/notion.id/*`、`~/Library/Application Support/Notion/Partitions/*/{Cache,Code Cache}/*`、`…/Partitions/*/Service Worker/CacheStorage` | M（Notion 未运行） | A | |
| 无规则 | Signal、LINE、KakaoTalk、Webex、Messenger | M | 通用 Chromium 规则 | |

### 5.6 自动更新器残留（三家开源都没有单独成类，但实测是 GB 级）

| 路径 / 规则 | 来源（默认） | 建议 | 注意 |
|---|---|---|---|
| Sparkle：`~/Library/Caches/<id>/org.sparkle-project.Sparkle/{Installation,Launcher,PersistentDownloads}/*` | M：仅 Codex（暂存版本 ≤ 已安装版本，或 >30 天；无 Sparkle 进程、lsof 空闲）；P：`~/Library/Caches/org.sparkle-project.Sparkle` 作为残留搜索位置；实测微信 1.9GB | A（App 未运行、无 Autoupdate/Updater 进程、暂存版本 ≤ 已安装版本或 >30 天） | |
| Squirrel/ShipIt：`~/Library/Caches/<id>.ShipIt/update.*` | M：卸载残留模板包含 `~/Library/Caches/<id>.ShipIt`；实测 Cursor（`com.todesktop.<id>.ShipIt`）1.9GB | A（App 与 ShipIt 进程均未运行） | 同目录 `ShipItState.plist` 表示进行中的更新，存在时谨慎 |
| electron-updater：`~/Library/Caches/<app>-updater/pending/*` | M：卸载残留 `~/Library/Caches/<V>-updater`；实测 0.7GB | A（App 未运行） | |
| Electron 下载缓存：`~/Library/Caches/electron/*`、`~/.cache/electron/*` | M（默认）；实测 0.35GB | A | |
| 飞书更新：`~/Library/Application Support/{LarkShell,LarkInternational}/update/update_downloading/*.{zip,dmg,pkg}` | M：≥3 天（默认） | A | |
| Google/Edge 更新器：见 5.4 | M | A | |
| `~/Library/Application Support/Citro Labs/EgoUpdater/crx_cache/*`、`~/Library/Application Support/Tabbit/TabbitUpdater/crx_cache/*` | M：≥3 天的文件（默认） | A | |
| JetBrains Toolbox 旧 IDE 版本：`~/Library/Application Support/JetBrains/Toolbox/apps/<product>/ch-*/<version>` | M：保留最新与 `current`（因默认白名单实际为可选） | B | |
| Autodesk Fusion 旧包：`~/Library/Application Support/Autodesk/webdeploy/production/<40位hex>` | M：版本严格旧于当前 `Autodesk Fusion.app` 指向（默认） | A | |
| AI CLI 旧版本：`~/.local/share/claude/versions/<v>`、`~/.local/share/cursor-agent/versions/<v>`、`~/Library/Application Support/Cursor/User/globalStorage/anysphere.cursor-agent-worker/agent-cli/.local/share/cursor-agent/versions/<v>`、`~/.copilot/pkg/universal/<v>`、`~/Library/Application Support/Claude/{claude-code,claude-code-vm}/<v>`、`~/.codex/packages/app-server-daemon/releases/<name>` | M：保留最新 + 启动器指向的版本（`~/.local/bin/claude` 等），每个版本需 lsof 空闲（需 sudo）（默认） | A | |
| `/Applications/Install macOS*.app` | 见 5.1 | B | |

### 5.7 Xcode / Apple 平台开发

守卫（M）：XG = Xcode、xcodebuild、xctest、XCTRunner、XCBBuildService、swift-frontend 均未运行；SG = 再加 Simulator、simctl 未运行且 `xcrun simctl list devices booted -j` 无已启动设备。DevCleaner 在 Xcode 运行时弹警告。

| 路径 / 规则 | 来源（默认） | 建议 | 注意 |
|---|---|---|---|
| `~/Library/Developer/Xcode/DerivedData/*`（逐项目） | L（默认）；M（XG，默认）；P（列出，不选）；C（默认）；D（不选，用 `info.plist` 的 `WorkspacePath` 显示项目真实路径）；CC `clean junk` | A | 其中 `SourcePackages` 删除后需联网重新解析包；显示项目名与最后修改时间 |
| `~/Library/Developer/Xcode/DerivedData/ModuleCache.noindex/` | L App Store 版（默认）；C：模块缓存**不自动选** | B | 重建较慢 |
| `~/Library/Caches/com.apple.dt.Xcode/*` + `$DARWIN_USER_CACHE_DIR/com.apple.dt.Xcode` | L（默认）；M（XG，默认） | A | |
| `~/Library/Caches/com.apple.dt.xcodebuild/`、`~/Library/Caches/com.apple.dt.Xcode.sourcecontrol.Git/` | P（列出） | A | |
| `~/Library/Developer/Xcode/Products/*` | M（XG，默认） | A | |
| `~/Library/Developer/Xcode/{iOS,macOS,watchOS,tvOS,visionOS,xrOS} DeviceSupport/<版本>` | L：全部列出（不选）；M：**按 mtime 保留最新 2 个**（`MOLE_XCODE_DEVICE_SUPPORT_KEEP`），XCTest 守卫（默认）；D：**每个 OS 保留最新**（默认）；C：Xcode Junk（默认） | A（每个平台保留最新 N=1~2 个） | 删后下次连设备需重新“Copying shared cache symbols”，watchOS 可达 1 小时 |
| `<各 DeviceSupport>/*/Symbols/System/Library/Caches/*`、`<各 DeviceSupport>/*.log` | M（默认） | A | |
| `~/Library/Developer/Xcode/Archives/**/*.xcarchive` | L（不选）；M（提示）；D（不选，解析 Info.plist 显示名称/版本/是否已上传）；C（不自动选） | **C/B**（永不默认） | 含 dSYM，删除后无法符号化线上崩溃 |
| `~/Library/Developer/Xcode/iOS Device Logs/`、`~/Library/Developer/Xcode/DeviceLogs/` | L（不选）；D：按 iOS 版本分组，保留最新（默认） | A（保留最新） | |
| `~/Library/Developer/Xcode/DocumentationCache/`、`~/Library/Developer/Shared/Documentation` | L（不选）；D（不选） | B | 可重新下载 |
| `~/Library/Developer/Xcode/UserData/IB Support/*` | M（XG，默认） | A | `~/Library/Developer/Xcode/UserData/` 其余（代码片段、快捷键、主题）为 **X**（P 把整个 UserData 列为可删，危险） |
| `~/Library/Developer/CoreSimulator/Caches/*`、`~/Library/Developer/CoreSimulator/Devices/*/data/tmp/*`、`~/Library/Logs/CoreSimulator/*` | M（SG，默认） | A | |
| 已关机模拟器内：`~/Library/Developer/CoreSimulator/Devices/<udid>/{data/private/var/MobileAsset/AssetsV2,data/var/db/diagnostics,data/var/db/uuidtext,data/Library/Caches,data/Library/Application Support/PRBPosterExtensionDataStore}` | M：`device.plist` 的 `state`=1（Shutdown）且未标记删除（默认） | A | |
| 不可用模拟器：`xcrun simctl delete unavailable`（设置 `DEVELOPER_DIR`） | M：仅当 `xcrun simctl list devices unavailable` 非空且 `xcodebuild -checkFirstLaunchStatus` 通过（默认）；从不退回 `rm` | A | 多个 Xcode 且未设 `DEVELOPER_DIR` 时跳过 |
| `~/Library/Developer/CoreSimulator/Devices/`（整体或逐设备） | L：`~/Library/Developer/CoreSimulator/` 整体（不选）；P（列出）；M（提示） | B（逐设备列出名称/运行时/最后启动时间；删除用 `xcrun simctl delete <udid>`） | 设备内有用户测试数据 |
| `~/Library/Developer/CoreSimulator/Profiles/Runtimes/*/Contents/Resources/RuntimeRoot/System/Library/Caches/*` | M（SG，默认） | A | |
| `~/Library/Developer/XCTestDevices/*` | M（XCTest 守卫 + 无已启动设备，默认） | A | 大量 APFS 克隆，释放量可能远小于 `du` |
| `$(getconf DARWIN_USER_TEMP_DIR)/instruments*.ktrace` | M：≥1 天、Instruments 未运行（默认） | A | |
| `$(getconf DARWIN_USER_CACHE_DIR)/clang/*` | M：Xcode/clang/clangd/swiftc/sourcekit-lsp/SourceKitService 等未运行（默认） | A | |
| `~/Library/Developer/DeveloperDiskImages/` | P（列出） | B | |
| SwiftPM：`~/.cache/swift-package-manager/*`、`~/Library/Caches/org.swift.swiftpm/*` | M（默认） | A | `~/.swiftpm/`（P 列出）含配置/证书，B |
| CocoaPods：`~/Library/Caches/CocoaPods/*` | P（列出）；M：被 `~/Library/Caches/*` 通扫删除 | A | `~/.cocoapods/repos/`（P 列出）为 spec 仓库，B |
| Carthage：`~/Library/Caches/org.carthage.CarthageKit/` | P（列出） | A | `~/Carthage/`（P）B |
| `~/.dartServer/.analysis-driver/*` | M（dart 相关进程未运行，默认） | A | |
| Flutter：`~/Library/Caches/flutter_engine/`；`~/.pub-cache/` | P（列出）；M：`~/.cache/flutter/*` 规则已注释掉 | A / B | `.pub-cache` 含全局激活的工具 |

### 5.8 包管理器与语言工具链

> 原则（M 的做法 + uv 官方文档“永远不要直接修改缓存目录”）：**优先调用工具自带命令**；只有工具不可用且无进程在跑时才删目录；“安装目录/全局包/工具链”不是缓存，只做 C。

| 生态 | 规则 | 来源（默认） | 建议 |
|---|---|---|---|
| npm | `npm cache clean --force`（根目录取自 `npm config get cache`）；另删 `~/.npm/_cacache/*`、`~/.npm/_logs/*`、`~/.npm/_prebuilds/*`；保留 `~/.npm/_npx` | M（默认）；P：`~/.npm/` 整体（列出） | A |
| pnpm | `pnpm store prune`（`COREPACK_ENABLE_NETWORK=0`，任何 pnpm 进程在跑则跳过）；`~/Library/Caches/pnpm/metadata*/*`；**store（`~/Library/pnpm/store`）只 prune 不删**；`~/Library/Caches/pnpm/dlx*` 保护 | M（默认）；P：`~/Library/pnpm/store`（列出） | A（命令）；store 整删为 B |
| Corepack | `corepack cache clean`；回退删 `${COREPACK_HOME:-~/.cache/node/corepack}/*` | M（默认） | A |
| Bun | `bun pm cache rm`（在临时目录执行）；回退 `~/.bun/install/cache/*` | M（bun/bunx 未运行，默认）；P（列出） | A |
| Yarn | Classic：`~/Library/Caches/Yarn/*`（M 默认）、`~/.cache/yarn/`、`~/.yarn-cache/`（P）；**Berry 全局缓存 `~/.yarn/berry/cache` 保护**（M，V1.68 修复）；`~/.yarn/global/`（P）为全局安装包 | M、P | A；Berry 为 X；global 为 C |
| tnpm | `~/.tnpm/_cacache/*`、`~/.tnpm/_logs/*` | M（默认） | A |
| 前端工具缓存 | `~/Library/Caches/typescript/*`、`~/.cache/typescript/*`（编辑器/tsserver 未运行）；`~/.cache/node-gyp/*`、`~/.node-gyp/*`、`~/.turbo/cache/*`、`~/.vite/cache/*`、`~/.cache/vite/*`、`~/.cache/webpack/*`、`~/.parcel-cache/*`、`~/.cache/eslint/*`、`~/.cache/prettier/*` | M（默认） | A |
| Node 运行时 | `~/.nvm/versions/node/*/`、`~/.nvm/`、`/usr/local/lib/node_modules/`（全局包） | P（列出） | C |
| Deno | `${DENO_DIR:-~/Library/Caches/deno}` | P（列出）；M（提示） | B |
| pip | `pip3 cache purge`（仅当 `pip3 --version` 2 秒内返回，避免弹出“安装命令行工具”对话框）；`~/Library/Caches/pip/` | M（默认）；P（列出） | A |
| uv | `UV_LOCK_TIMEOUT=3 uv cache prune`（根目录取自 `uv cache dir`）；仅当 uv 不可用且无 uv/uvx 进程时回退删 `~/.cache/uv/*`；`~/.local/share/uv/`（P 列出）是 Python 安装与工具，`~/.config/uv/` 是配置 | M（默认）；P | A（命令）；后两者 C / X |
| conda / mamba | `conda clean --yes --index-cache --tarballs --logfiles`（**从不** `--packages`/`--all`）；`micromamba/mamba clean --yes --index-cache --tarballs`；`~/.conda/`、`~/anaconda3/`、`~/miniconda3/`（P 整体列出=整个发行版） | M（默认，若 pkgs 目录在白名单则跳过）；P | A（命令）；整体目录 X/C |
| Poetry / PDM | `~/.cache/poetry/*`、`~/Library/Caches/pypoetry/artifacts/*`、`~/Library/Caches/pypoetry/cache/*`；PDM `~/Library/Caches/pdm/{hashes,http,wheels,metadata}/*`；**保护** `pypoetry/virtualenvs*`、`pdm/packages*`、`pdm/plugins*`；`~/Library/Application Support/pypoetry/`（P 列出）是配置 | M（默认）；P | A；保护项 X |
| Python 杂项 | `~/.cache/ruff/*`、`~/.cache/mypy/*`、`~/.pytest_cache/*`、`~/.pyenv/cache/*`、`~/Library/Application Support/pyinstaller/bincache*` | M（默认）；P：`~/.pyenv/cache/`、`~/.pyenv/`（整体=已装 Python） | A；`~/.pyenv/` 整体 C |
| Jupyter / 模型 | `~/.jupyter/runtime` **保护**（活动连接元数据）；Hugging Face `${HF_HOME:-~/.cache/huggingface}`、PyTorch、TensorFlow 不清 | M | X / C |
| Go | `env GOFLAGS=-modcacherw GOTOOLCHAIN=local GOMODCACHE=<root> go clean -modcache`（go/gopls 未运行）；`go clean -cache`；拒绝根为 `/`、`~`、`~/Library`、`~/Library/Caches`、`~/.cache`、`~/go`；`~/go/pkg/mod/`（只读文件，必须用命令）、`~/go/bin/`（P 列出=用户安装的二进制） | M（默认）；P | A（命令）；`~/go/bin` X |
| Rust | `<CARGO_HOME or ~/.cargo>/registry/cache/*`（cargo/rustc 等未运行）；`<RUSTUP_HOME or ~/.rustup>/downloads/*`；非默认工具链只提示；**不碰** `bin/`、`toolchains`、`registry/src`、`registry/index`、`git/`；`~/.cargo/`、`~/.cargo/git/`、`~/.cargo/registry/`（P 列出） | M（默认）；P | A；`registry/src`、`git` 为 B；`~/.cargo` 整体 X；工具链 C（`rustup toolchain uninstall`） |
| Gradle | `~/.gradle/notifications/*`、`~/.gradle/workers/*`（无 Gradle daemon、`~/.gradle` 非符号链接）默认；`~/.gradle/daemon/*`、`~/.gradle/caches/build-cache-*/*` 在默认白名单（可选）；`~/.gradle/caches`（提示）；`~/.gradle/wrapper` 不碰；P：`~/.gradle/caches/`、`~/.gradle/wrapper/` | M；P；C：用户缓存自动选择时**排除 Gradle** | notifications/workers A；caches、wrapper B（Gradle 会自清理，重下代价大） |
| Maven / Ivy / sbt / Coursier | `~/.m2/repository`（提示；P 列出整个 `~/.m2/`）；`~/.ivy2/cache`（提示）；`~/.sbt/boot`、`~/.sbt/launchers` 不碰；`~/Library/Caches/Coursier` 保护 | M、P | C（`~/.m2/repository` 可能有只存在本机的 `mvn install` 产物；`~/.m2/settings.xml` 为 X） |
| Ruby / PHP / Perl | `~/.rbenv/cache/*`、`~/.gem/specs/*`、`~/.gem/ruby/*/cache/*.gem`、`~/.bundle/cache/*`、`~/.cpan/build/*`、`~/.composer/cache/*`、`~/Library/Caches/composer/*` | M（默认）；P：`~/.composer/cache/`、`~/.gem/`（整体） | A；`~/.gem` 整体 X |
| .NET | `~/.local/share/NuGet/http-cache/*`、`…/NuGet/plugin-cache/*`、`…/NuGet/v3-cache`、`…/NuGet/plugins-cache`（dotnet/msbuild/mono 未运行）；`~/.nuget/packages`（提示） | M | A；packages C |
| Homebrew | `~/Library/Caches/Homebrew/downloads/*`（任意年龄，打开中的 `*.incomplete` 保留；**永不碰** `api/`、`bootsnap/`、锁目录）；`brew cleanup --prune=30`（环境变量 `HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_AUTOREMOVE=1 NONINTERACTIVE=1`，每 7 天最多一次，120s 超时，事后恢复 `$(brew --prefix)/{bin,sbin}` 链接）；`brew autoremove` 只提示；`$(brew --prefix)/var/log` 下 `*.log`、`*.log.gz`、`*.log.N(.gz)` >7 天且未打开；**永不碰** `var/mysql`、`var/postgresql@*`、`var/redis`、`var/lib`、`var/run` | M（默认）；P：模拟 `brew cleanup --prune=all` 移入废纸篓（`~/Library/Caches/Homebrew/downloads/*` 及 `Cask, api-source, gh-actions-artifact, cargo_cache, go_cache, go_mod_cache, glide_home, java_cache, npm_cache, pip_cache, gclient_cache`、`~/Library/Logs/Homebrew/*`）+ `brew autoremove` | A（命令）；autoremove B |
| Nix / mise / fvm | `nix-store --gc`（不做 `nix-collect-garbage -d`）；`mise cache clear`（回退 `<mise cache path>/*`）；`${MISE_DATA_DIR:-~/.local/share/mise}/installs/*`、`${FVM_CACHE_PATH:-~/fvm}/versions`（提示）；P 列出 `/nix/store/`、`~/.cache/nix/` | M；P | 命令 A；`/nix/store` **X**；installs C |
| 其它构建/语言 | Bazel `~/.cache/bazel/*`；Zig `~/.cache/zig/*`；Arduino `~/Library/Arduino15/staging/{packages,libraries}/*`；Hex `~/.hex/cache/*`；opam `~/.opam/download-cache/*`；Haskell `~/.stack/`（P 列出；M 不碰 `~/.stack/programs`、`~/.cabal/packages`） | M（默认）；P | A；`~/.stack` C |
| CI / 云 CLI | `~/.cache/terraform/*`、`~/.grafana/cache/*`、`~/.jenkins/workspace/*/target/*`、`~/.cache/gitlab-runner/*`、`~/.github/cache/*`、`~/.circleci/cache/*`、`~/.sonar/cache/*`、`~/.kube/cache/discovery`、`~/.kube/cache/http`、`~/.config/gcloud/logs/*`、`~/.azure/logs/*`；`gh config clear-cache`；**整个 `~/.aws` 保护** | M（默认） | A |
| 网络 / Shell | `~/.cache/curl/*`、`~/.cache/wget/*`、`~/Library/Caches/curl/*`、`~/Library/Caches/wget/*`、`~/.oh-my-zsh/cache/*`（保留 `completions`）、`~/.cache/pre-commit/*`、`~/.zcompdump*`、`~/.lesshst`、`~/.viminfo.tmp` | M（默认） | A |
| 其它 | `~/Library/Caches/cargo-xwin`（实测 1.1GB） | 实测 | A |

### 5.9 IDE / 编辑器

| 路径 / 规则 | 来源（默认） | 建议 | 注意 |
|---|---|---|---|
| VS Code：`~/Library/Application Support/Code/{logs,Cache,CachedExtensionVSIXs,CachedData}/*`、`…/Code/WebStorage/*/CacheStorage/*` | M（VS Code 未运行，默认）；P：`Code/` 下 `Cache, GPUCache, CachedConfigurations, CachedData, CachedExtensionVSIXs, CachedExtensions, CachedProfilesData, Code Cache, User`（列出） | A | **`Code/User`（设置、片段、`workspaceStorage`）为 X**，P 把它列为可删 |
| VS Code / Cursor：过期扩展 `~/.vscode/extensions/<key>`、`~/.vscode-insiders/extensions/<key>`、`~/.cursor/extensions/<key>`（`<root>/.obsolete` 中标记为 true 的） | M（默认） | A | `~/.vscode/`、`~/.cursor/` 整体为 X |
| VS Code / Cursor / Zed：`…/User/workspaceStorage/*`（`workspace.json` 的 `folder` 已不存在） | P（列出） | B | |
| Cursor：`~/Library/Application Support/Cursor/{Cache,CachedData,CachedExtensionVSIXs,Code Cache,GPUCache,DawnGraphiteCache,DawnWebGPUCache,logs}/*`、`…/Cursor/WebStorage/*/CacheStorage/*` | M（Cursor 未运行，默认）；P（列出） | A | |
| CodeBuddy CN / Qoder：`~/Library/Application Support/{CodeBuddy CN,Qoder}/{同上 8 项}/*`；`~/Library/Application Support/CodeBuddyExtension/{Cache,logs}/*` | M（默认） | A | Windsurf、Trae、Kiro 只被通用 Chromium 清扫覆盖（实测 `~/Library/Caches/Trae CN` 1.2GB） |
| Zed：`~/Library/Caches/Zed/*`、`~/Library/Application Support/Zed/node/cache/*`、`…/Zed/node/node-v*/cache/*`、`~/Library/Logs/Zed/*` | M（默认）；P | A | `~/.config/zed/`（P 列出）为配置，X |
| Sublime：`~/Library/Caches/com.sublimetext.*/*` | M（活跃属主） | A | |
| JetBrains：`~/Library/Logs/JetBrains/*` | M（默认）；P | A | |
| JetBrains：`~/Library/Caches/JetBrains/<Product><YYYY.N>`、`~/Library/Application Support/JetBrains/<Product><YYYY.N>` | M：**默认白名单**，只对“旧版本数据/未使用缓存/2020 年前插件目录”做提示；P：三个 JetBrains 根目录整体列出并作为卸载强制项；L：IntelliJ/Android Studio/PhpStorm 首次扫描时默认取消勾选 | 当前版本 X；旧版本 B | 缓存中含 **Local History**（本地文件历史）与索引，清理后需全量重建索引（Mole #269） |
| Android Studio：`~/Library/Caches/Google/AndroidStudio*/*`、`~/.android/build-cache/*`、`~/.android/cache/*`、`~/Library/Logs/AndroidStudio/` | M（默认）；P | A | **`~/.android/` 整体为 X**（含 `debug.keystore`、`adbkey`、`avd/`），P 把它列为可删 |
| Android SDK：`${ANDROID_AVD_HOME:-~/.android/avd}`、`${ANDROID_HOME:-${ANDROID_SDK_ROOT:-~/Library/Android/sdk}}/system-images`、`~/Library/Android/sdk/ndk/<非最新版本>` | M（提示；不调用 sdkmanager/avdmanager） | C（实测 AVD 18.5GB） | |
| Expo：`~/.expo/{expo-go,android-apk-cache,ios-simulator-app-cache,native-modules-cache,schema-cache,template-cache,versions-cache}/*` | M（默认，保留 `~/.expo/state.json`） | A | |
| 数据库 / API 工具：`~/Library/Caches/com.sequel-ace.sequel-ace/*`、`~/Library/Caches/com.eggerapps.Sequel-Pro/*`、`~/Library/Caches/redis-desktop-manager/*`、`~/Library/Caches/com.postmanlabs.mac/*`、`~/Library/Application Support/Postman/Partitions/*/{Cache,Code Cache}/*`、`~/Library/Caches/com.konghq.insomnia/*`、`~/Library/Caches/com.tinyapp.TablePlus/*`、`~/Library/Caches/com.getpaw.Paw/*`、`~/Library/Caches/com.charlesproxy.charles/*`、`~/Library/Caches/com.proxyman.NSProxy/*` | M（默认） | A | Navicat、DBeaver、RedisInsight 缓存被保护（X） |
| 崩溃 SDK 与杂项：`~/Library/Caches/SentryCrash/*`、`~/Library/Caches/KSCrash/*`、`~/Library/Caches/com.crashlytics.data/*`、`~/Library/Caches/com.unity3d.*/*`、`~/Library/Caches/com.mongodb.compass/*`、`~/Library/Caches/com.github.GitHubDesktop/*`、`~/.cache/prisma/*`、`~/Library/Application Support/com.wondershare.Installer/*` | M（默认） | A | |

### 5.10 AI 工具与本地模型

| 路径 / 规则 | 来源（默认） | 建议 | 注意 |
|---|---|---|---|
| Claude Desktop：`~/Library/Application Support/Claude/{Cache,Code Cache,GPUCache,DawnGraphiteCache,DawnWebGPUCache,sentry}/*`、`~/Library/Caches/com.anthropic.claudefordesktop/*`、`~/Library/Logs/Claude/*` | M（Claude 未运行，默认）；C：AI Clutter › AI Junk Files | A | |
| Claude Desktop 已卸载后的 VM 包：`~/Library/Application Support/Claude/vm_bundles/*.bundle` | M：Claude 未安装、无进程、7 天未动、mdfind 查不到（默认） | A | |
| Codex / ChatGPT：`~/Library/Caches/Codex/Default/{Cache,Code Cache}/*`、`~/Library/Caches/Codex/codex-browser-app/{Cache,Code Cache}/*`、`~/Library/Caches/Codex/Default/Partitions/*/{Cache,Code Cache}/*`、`~/Library/Caches/com.openai.chat/*`；`~/Library/Application Support/Codex/Crashpad/pending/*`（>30 天）；`~/.cache/codex-runtimes/<过期或不完整>`；`~/.codex/.tmp/bundled-marketplaces/*`、`~/.codex/.tmp/marketplaces/.staging/*`（特定名字，>30 天） | M（默认） | A | |
| Cursor Agent 日志：`~/.local/share/cursor-agent/**/*.log`（>7 天）、`~/Library/Application Support/Cursor/User/globalStorage/anysphere.cursor-agent-worker/**/cursor-agent-worker-*.log`（>7 天） | M（默认） | A | |
| 其它：LM Studio `~/Library/Caches/com.lmstudio.lmstudio/*`；Antigravity `~/Library/Application Support/Antigravity/{Cache,Code Cache,GPUCache,DawnGraphiteCache,DawnWebGPUCache}/*`、`~/.gemini/antigravity-browser-profile/Default/…`；OpenCode `~/.cache/opencode/*`；Filo、T3 Code 的 Cache/Code Cache | M（默认） | A | **永不**：`~/.cache/lm-studio`（LM Studio ≤0.3.5 的整个 home）、`~/.gemini/tmp`、`~/.gemini/antigravity` |
| AI 工具状态（**保护**）：`~/.claude`（及 `projects`、`file-history`、`plans`、`tasks`、`plugins`、`skills`、`backups`、`paste-cache`、`history.jsonl`）、`~/Library/Application Support/Codex`、`~/.codex/{sessions,archived_sessions,sqlite,memories,attachments,generated_images,computer-use,plugins,auth.json,history.jsonl,session_index.jsonl,state_*.sqlite,logs_*.sqlite}`、`~/.grok/sessions` | M（Mole #823 曾永久删除 `~/.claude` 记忆文件后加入） | X | |
| 本地模型：`~/.ollama/models`、`~/.lmstudio/models`、`${HF_HOME:-~/.cache/huggingface}` | M：提示/默认白名单；C：AI Clutter › Local Models（比较版本、判断本机能否运行） | C | 实测 HF 1.2GB |
| 浏览器自动化：`~/Library/Caches/ms-playwright*`（实测 2.4GB）、`~/.cache/puppeteer`、`~/Library/Caches/Cypress*`、`~/Library/Caches/camoufox*` | M：保护 | C（可用 `npx playwright install` 重下，但离线会导致测试失败） | |
| 自动化临时 profile：`$(getconf DARWIN_USER_TEMP_DIR){playwright_chromiumdev_profile-*,puppeteer_dev_chrome_profile-*,puppeteer_dev_firefox_profile-*,agent-browser-chrome-<uuid>}`；Playwright MCP `~/Library/Caches/ms-playwright-mcp/mcp-*/Default/{Cache,Code Cache,GPUCache,DawnGraphiteCache,DawnWebGPUCache}/*`；Chrome DevTools MCP `~/.cache/chrome-devtools-mcp/chrome-profile/Default/{…}/*`；`~/.agent-browser/browsers/chrome-<旧版本>` | M：≥2 小时且无引用 / profile 未在用（默认） | A | |
| AI Agent worktree：`~/.codex/worktrees`、`~/.t3/worktrees`、各代码根下 `*/.claude/worktrees` | M：提示用 `git worktree remove` | C | 每个 worktree 可能各带一份 `node_modules` |

### 5.11 容器与虚拟机

| 路径 / 规则 | 来源（默认） | 建议 | 注意 |
|---|---|---|---|
| Docker：`docker builder prune -f --filter until=168h`、`docker image prune -f`（仅悬空镜像） | M：仅当上下文是本地 `unix://` socket 且 `docker info` 已能响应（**从不启动 Docker**）；从不删容器、卷、网络、带标签镜像（默认） | A（命令）；`docker system prune`（不带 `--volumes`）为 B | |
| `~/Library/Containers/com.docker.docker/Data`（`Docker.raw`，实测 15.5GB） | M：提示；保护 | **X / C** | 稀疏文件；不要在 Finder 中移动；缩小磁盘会删除全部容器镜像；用 Docker Desktop “Clean up” 或 prune |
| `~/.docker/buildx/cache/*`；Podman `~/.local/share/containers/storage/tmp/*` | M（默认） | A | `~/.docker` 根目录 X |
| OrbStack `~/Library/Group Containers/*dev.orbstack/data`、`~/OrbStack`；Lima/Colima `~/.lima`、`~/.colima/_lima` | M：提示、保护 | C | |
| `~/Library/Caches/lima/download/by-url-sha256/*`、`~/.vagrant.d/tmp/*`、`~/VirtualBox VMs/.cache` | M（默认） | A | |
| UTM：`~/Library/Caches/com.utmapp.UTM/*`、`~/Library/Containers/com.utmapp.UTM/Data/Library/Caches/*`、`…/Data/tmp/*` | M（UTM 未运行，默认） | A | VM 磁盘永不删除 |
| Parallels `~/Library/Caches/com.parallels.*`；VMware `~/Library/Caches/com.vmware.fusion`（保护） | M | A / X | |
| Tart：`tart prune --entries caches --older-than 30` | M（tart 未运行，默认） | A | |

### 5.12 设计、影音、游戏及其它 App 缓存（均来自 M，默认执行；建议 A，除非另注）

- **Adobe**：`~/Library/Caches/Adobe/*`、`~/Library/Caches/com.adobe.*/*`（任一 `/Applications/Adobe*/…app` 运行时跳过；名为 `Adobe *` 的目录受保护）；媒体缓存 `~/Library/Application Support/Adobe/Common/Media Cache Files/*`（Premiere Pro、After Effects、Media Encoder、Audition、Prelude、Character Animator、Premiere Elements、Premiere Rush 均未运行；保留 `Media Cache` 数据库目录；Adobe 官方建议在 App 设置中删除）。
- **Figma**：`~/Library/Caches/com.figma.Desktop/*`、`~/Library/Caches/com.figma.agent/*`、`~/Library/Application Support/Figma/DesktopProfile/*/{Cache,Code Cache,GPUCache,DawnGraphiteCache,DawnWebGPUCache}/*`。
- **Sketch**：`~/Library/Caches/com.bohemiancoding.sketch3/*`（L、M）、`~/Library/Application Support/com.bohemiancoding.sketch3/cache/*`（M）、`~/Library/Application Support/com.bohemiancoding.sketch3/crash.log/`、`~/Library/Logs/com.bohemiancoding.sketch3/`（L）。
- **视频剪辑**：ScreenFlow `~/Library/Caches/net.telestream.screenflow10/*`；Final Cut `~/Library/Caches/com.apple.FinalCut/*`；DaVinci `~/Library/Caches/com.blackmagic-design.DaVinciResolve/*`、`~/Movies/CacheClip/*`；Premiere `~/Library/Caches/com.adobe.PremierePro.*/*`；**剪映专业版** `~/Movies/JianyingPro/User Data/Cache/{recognize,frameThumbnail,audioWave,AlgorithmCache,ILASDKDB,ttsTemp,tmp}`（整目录，进程 VideoFusion-macOS 未运行）。
- **音乐/视频（国内）**：QQ 音乐 `~/Library/Caches/com.tencent.QQMusic/*`、`~/Library/Caches/com.tencent.QQMusicMac/*`、`~/Library/Containers/com.tencent.QQMusicMac/Data/Library/Caches/*`、`…/Data/Library/Application Support/QQMusicMac/{iRRCache,iLog,iCache,iTemp}/*`（**保留 `iDownloadProxy` 离线下载**）；酷狗 `~/Library/Caches/com.kugou.mac/*`；酷我 `~/Library/Caches/com.kuwo.mac/*`；爱奇艺 `~/Library/Caches/com.iqiyi.player`（整目录）；腾讯视频 `~/Library/Caches/com.tencent.tenvideo`（整目录）与 `~/Library/Containers/com.tencent.tenvideo/Data/Library/Application Support/{Upgrade,VideoNative,documentCache}/*`；哔哩哔哩 `~/Library/Caches/tv.danmaku.bili/*`；斗鱼 `~/Library/Caches/com.douyu.*/*`；虎牙 `~/Library/Caches/com.huya.*/*`；SenPlayer `~/Library/Containers/com.wuziqi.SenPlayer/Data/tmp/videoCache/*`；Stremio `~/Library/Caches/smart.stremio*/*`、`~/Library/Application Support/stremio/stremio-server/stremio-cache/*`；Apple TV `~/Library/Caches/com.apple.TV/*`；Apple Podcasts `~/Library/Containers/com.apple.podcasts/Data/tmp/StreamedMedia`、`…/Data/tmp/*.heic`、`…/Data/tmp/*.img`、`…/Data/tmp/*CFNetworkDownload*.tmp`。
- **刻意不清（X）**：Spotify（离线曲库在 `~/Library/Application Support/Spotify/PersistentCache` / 缓存目录中；CleanMyMac 安全数据库同样排除；只做 C）、`com.apple.Music`、`com.apple.podcasts`（下载在 Group Container 的 `Library/Cache` 中）、Plex、网易云音乐 `com.netease.163music`、IINA、VLC、mpv、CleanShot、Camo、Xnip、Spark、Airmail、Todoist、Any.do 的缓存目录。
- **游戏**：Steam `~/Library/Caches/com.valvesoftware.steam/*`、`~/Library/Application Support/Steam/{htmlcache,appcache,depotcache,steamapps/shadercache,logs}/*`（**永不** `steamapps/common`、`userdata`）；Epic `~/Library/Caches/com.epicgames.EpicGamesLauncher/*`；Battle.net `~/Library/Caches/com.blizzard.Battle.net/*`、`~/Library/Application Support/Battle.net/Cache/*`；EA `~/Library/Caches/com.ea.*/*`；GOG `~/Library/Caches/com.gog.galaxy/*`；Riot `~/Library/Caches/com.riotgames.*/*`；Minecraft `~/Library/Application Support/minecraft/{logs,crash-reports,webcache,webcache2}/*`；Lunar Client `~/.lunarclient/{game-cache,launcher-cache,logs}/*`；PCSX2、RPCS3 的缓存/日志。
- **下载工具**：`~/Library/Caches/net.xmac.aria2gui`、`~/Library/Caches/org.m0k.transmission`、`~/Library/Caches/com.qbittorrent.qBittorrent`、`~/Library/Caches/com.downie.Downie-*`（整目录）；`~/Library/Caches/com.folx.*/*`、`~/Library/Caches/com.charlessoft.pacifist/*`；Neat Download Manager 未完成分片 `~/Library/Application Support/com.NeatDownloadManager/<数字>`（含 `seg.x0` 且 ≥30 天；保留 `NeatDB.db`）。
- **效率/笔记/工具**：Obsidian `~/Library/Caches/md.obsidian/*`、`~/Library/Application Support/obsidian/{Cache,Code Cache}/*`、其 Service Worker（永不 IndexedDB、Local Storage、`obsidian.json`）；Logseq/Bear/Evernote/印象笔记 `~/Library/Caches/{com.logseq.*,com.bear-writer.*,com.evernote.*,com.yinxiang.*}/*`；Alfred、The Unarchiver、Warp（`~/Library/Caches/dev.warp.Warp-Stable/*`、`~/Library/Logs/warp.log`）、Ghostty；**微信输入法** `~/Library/Application Support/WeType/{com.onevcat.Kingfisher.ImageCache.WeType,DictUpdate}/*`；mihomo-party 的 Chromium 缓存与日志；有道词典 `~/Library/Caches/com.youdao.YoudaoDict`、欧路 `~/Library/Caches/com.eudic.*`、Bob `~/Library/Caches/com.bob-build.Bob`（整目录）；远程桌面 `~/Library/Caches/{com.teamviewer.*,com.anydesk.*,com.todesk.*,com.sunlogin.*}/*`；富途 `~/Library/Containers/cn.futu.niuniu.nx/Data/Library/Application Support/LiveUpdate/mac_qtnn/*`；夸克 `~/Library/Application Support/Quark/Cache/videoCache/*`。
- **3D**：Blender `~/Library/Caches/org.blenderfoundation.blender/*`；Cinema 4D `~/Library/Caches/com.maxon.cinema4d/*`；SketchUp `~/Library/Caches/com.sketchup.*/*`；Autodesk `~/Library/Caches/com.autodesk.*/*`（任一 Autodesk 进程运行时跳过——Mole #1390 就是 Fusion 后台进程把磁盘写满的事故）。

### 5.13 云盘与办公

| 路径 / 规则 | 来源（默认） | 建议 | 注意 |
|---|---|---|---|
| iCloud 云盘 `~/Library/Mobile Documents/**`（含 `com~apple~CloudDocs`，可能包含“桌面与文稿”）、`~/Library/Application Support/CloudDocs`（同步状态库）、`~/Library/Caches/CloudKit/**`（含 `com.apple.bird`） | M：保护 / 安全白名单；P：跳过 | **X** | `CloudKit/com.apple.bird/<hash>/MMCS/ClonedFiles` 曾有 101GB 的个例，只做 C：提示等待 `brctl status` 空闲或注销重登 |
| Dropbox / Google Drive / OneDrive / Box 的缓存与本地副本（`~/Library/CloudStorage/*`，FileProvider） | M：保护（`*dropbox*`、`*GoogleDrive*`、`*OneDrive*`、`*box.desktop*`）；C：Cloud Cleanup 提供“仅删本地副本（Unsync）” | C | 删除“仅云端”（dataless）文件不释放本地空间，却会**从所有设备删除** |
| 百度网盘 `~/Library/Caches/com.baidu.netdisk`（整目录）、`~/Library/Containers/com.baidu.netdisk/Data/Library/Application Support/baidunetdisk/Code Cache/{js,wasm}`；Teambition 网盘 `~/Library/Caches/com.alibaba.teambitiondisk` | M（BaiduNetdisk 未运行，默认） | A | |
| Office：`~/Library/Containers/com.microsoft.{Word,Excel}/Data/Library/Caches/*`、`…/Data/tmp/*`（lsof）；Outlook `~/Library/Caches/com.microsoft.Outlook/*`；WPS `~/Library/Caches/com.kingsoft.wpsoffice.mac`；Thunderbird `~/Library/Caches/org.mozilla.thunderbird/*`；Apple Mail `~/Library/Caches/com.apple.mail/*` | M（默认） | A | 微软共享组件（`UBF8T346G9.*` 群组容器、Microsoft AutoUpdate）X |

### 5.14 iOS 设备相关

| 路径 / 规则 | 来源（默认） | 建议 | 注意 |
|---|---|---|---|
| iOS 设备备份 `~/Library/Application Support/MobileSync/Backup/<UDID>/` | L（不选）；M（提示）；C：**除每台设备最新一个外全选**（默认） | B（读备份内 `Info.plist` 显示设备名、日期；默认保留每台设备最新） | 需 FDA；可能是用户唯一的手机备份 |
| IPSW 固件：`~/Library/iTunes/{iPhone,iPad,iPod,Apple TV} Software Updates/*.ipsw` | L：`~/Library/iTunes/` 下递归 `*.ipsw`（默认）；M（默认，lsof 未打开） | A | |
| Apple Configurator 固件：`~/Library/Group Containers/*.group.com.apple.configurator/**/*.ipsw` | M（默认） | A | |
| iOS 照片同步缓存 `~/Pictures/iPod Photo Cache/` | L（默认） | A | |
| Xcode 设备支持文件 | 见 5.7 | | |

### 5.15 邮件与信息

| 路径 / 规则 | 来源（默认） | 建议 | 注意 |
|---|---|---|---|
| 邮件下载副本：`~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads/<folder>/<file>`（及旧位置 `~/Library/Mail Downloads/`） | L（不选）；M：Mail 未运行、总量 ≥5MB、目录创建 >30 天、文件为**未修改的副本**（mtime ≤ 创建时间+2 秒等）才删（默认；容器路径因保护实际不删） | A（按 Mole 条件） | 对应 Mail 设置“移除未编辑的下载” |
| 邮件附件：`~/Library/Mail/V*/<账户UUID>/<邮箱>.mbox/**/Attachments/`（版本目录取自 `~/Library/Mail/PersistenceInfo.plist` 的 `LastUsedVersionDirectoryName`，macOS 13–27 为 `V10`） | L（不选）；C：**除用户修改过的附件外**全选（默认） | B | IMAP 账户可重新下载；**POP 与“我的 Mac 上”邮箱删除即永久丢失**；Mail 的“移除附件”会从服务器删除 |
| `~/Library/Mail/**` 其余、`~/Library/Messages/chat.db`、`~/Library/Messages/Attachments/` | M：保护 | X | 信息附件与数据库互相引用，手工删除会留下坏气泡；用“系统设置 › 储存空间”管理 |

### 5.16 安装包

| 路径 / 规则 | 来源（默认） | 建议 | 注意 |
|---|---|---|---|
| `*.dmg`、`*.pkg`、`*.mpkg`、`*.iso`、`*.xip`，以及前 50 个条目含 `.app/.pkg/.dmg/.xip` 的 `*.zip`；位置：`~/Downloads`、`~/Desktop`、`~/Documents`、`~/Public`、`~/Library/Downloads`、`/Users/Shared`、`/Users/Shared/Downloads`、`~/Library/Caches/Homebrew`、`~/Library/Mobile Documents/com~apple~CloudDocs/Downloads`、`~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads`、`~/Library/Application Support/Telegram Desktop`、`~/Downloads/Telegram Desktop`（深度 2） | M `mo installer`（**不预选**，永久删除）；L：`mdfind 'kMDItemKind == "Disk Image"'` 于 `~/Downloads`、`~/Desktop`、`~/Library/Containers/com.tencent.WeWorkMac/Data/Documents/Profiles`；C：Leftovers › Installers；B：Unused DMG Files；Nektony：Installation Files | B（标注“对应 App 已安装”；**检测是否仍挂载**：`hdiutil info`，提供“推出并删除”） | 挂载中的 DMG 删除后不释放空间（Fleet 报告每台 12–15GB 卡住）；iCloud 下载目录中的文件可能是 dataless |

### 5.17 Time Machine 本地快照与“可清除空间”

| 规则 | 来源（默认） | 建议 | 注意 |
|---|---|---|---|
| 列出快照：`tmutil listlocalsnapshots /`；含第三方快照：`diskutil apfs listSnapshots / -plist`（无需 sudo） | M：只报告（“macOS removes them when space runs low”），**从不调用 `deletelocalsnapshots`/`thinlocalsnapshots`**；DaisyDisk：列出估算大小并可删除；C：维护任务“瘦身 TM 快照” | C（列出 + 解释；可选的高级操作：`tmutil thinlocalsnapshots / <bytes> <urgency 1-4>` 或 `tmutil deletelocalsnapshots <日期>`） | 保留最新的 TM 快照（下次备份需要）；**永不碰** `com.apple.os.update-*`；第三方（CCC、群晖）快照只能由其 App 删除；快照大小因块共享只能估算 |
| 失败的 TM 备份：`<备份卷>/Backups.backupdb/**/*.inProgress` | M：TM 已配置、`tmutil status` 显示未运行、≥48 小时、非网络卷时用 `tmutil delete <path>`（默认） | B | |
| “可清除空间（Purgeable）” | C 维护任务、CC `optimize purgeable`、DaisyDisk（把 purgeable 拖进收集器强制清除）、B “Purgeable Space Clean” | C | 没有公开 API 触发；清掉的缓存会回来；只能如实展示“macOS 估算值” |

### 5.18 项目构建产物（合并 Mole `mo purge`、kondo、npkill、CleanMyMac CLI）

| 产物目录 | 必须的项目证据（取最严） | 来源 |
|---|---|---|
| `node_modules` | 父目录有 `package.json`；Mole 还要求锁文件与安装记录配对（`package-lock.json`/`npm-shrinkwrap.json` ↔ `node_modules/.package-lock.json`；`pnpm-lock.yaml` ↔ `.modules.yaml`；`yarn.lock` ↔ `.yarn-integrity` 或 `.yarn-state.yml`），且项目内没有比安装记录更新的文件 | M、N、K、CC |
| `.next`（Mole 在 `mo clean` 中只删 `.next/cache/*`）、`.nuxt`、`.svelte-kit`、`.parcel-cache` | 旁边有 `package.json` | M、N、CC |
| `.nx` / `.turbo` | 旁边有 `nx.json` / `turbo.json` | N、K、M |
| `.output` / `.vite` | 内含 `nitro.json` / 内含 `deps` | N、M |
| `.angular`、`storybook-static`、`.docusaurus`、`.astro`、`.expo`、`.metro` | Node 项目 | N、K、M |
| `coverage` | 内含 `coverage-final.json` / `lcov.info` / `clover.xml` | N（M 无证据要求） |
| `target` | `Cargo.toml`（Rust）/ `pom.xml`（Maven）/ `build.sbt`（含 `project/target`） | M、N、K、CC |
| `build`、`.gradle`、`.cxx` | `build.gradle(.kts)` / `settings.gradle`；CMake 的 `build` 需 `CMakeLists.txt`；Flutter 的 `build` 需 `pubspec.yaml` | N、K（**M 对 `build`、`dist` 不要求证据，风险较高**） |
| `venv`、`.venv`、`env` | 目录内有 `pyvenv.cfg` | N、M、K（v0.9 删 `.venv`，master 已移除）、CC |
| `__pycache__` | 直接包含 `*.pyc`/`*.pyo`（M） | M、N、K、CC |
| `.pytest_cache`、`.mypy_cache`、`.ruff_cache` | 内含 `CACHEDIR.TAG` | N、M、K |
| `.tox`、`.nox`、`__pypackages__`、`.ipynb_checkpoints`（`*.ipynb`）、`.pixi`（`pixi.toml`） | — | N、M、K |
| `obj` / `bin` | .NET：`obj` 内含 `project.assets.json`；`bin` 需父目录有 `*.csproj/*.fsproj/*.vbproj` 且存在 `bin/Debug` 或 `bin/Release` | N、M、K |
| `Pods` | `Podfile` | M、K、CC |
| `DerivedData` | 仅项目内（**永不** `~/Library/Developer/Xcode/DerivedData`） | M、CC |
| `.build`、`.swiftpm` | `Package.swift`；Mole：含非空 `checkouts/` 或 `repositories/` 时只删 `out`、`index-build`、`arm64-apple-macosx`、`x86_64-apple-macosx`、`aarch64-unknown-linux-gnu`、`x86_64-unknown-linux-gnu`，保留 `checkouts`、`repositories`、`artifacts`、`workspace-state.json` | M、N、K、CC |
| `.dart_tool`、`linux/flutter/ephemeral`、`windows/flutter/ephemeral` | `pubspec.yaml` | M、N、K |
| `vendor` | **仅 PHP**：`composer.json`（npkill 还要 `autoload.php`）；Go（`go.mod`）、Rails 的 `vendor` 一律保护 | M、N、K、CC |
| `_build`、`.elixir_ls`、`.elixir-tools`、`.lexical`（`deps` 只有 npkill 删） | `mix.exs` | N、K |
| `dist-newstyle`、`.stack-work` | `cabal.project` / `stack.yaml` | N、K |
| `.bloop`、`.metals` | Scala | N |
| `CMakeFiles`、`cmake-build-debug`、`cmake-build-release`、`cmake-build-*` | `CMakeLists.txt` | N、K、CC |
| Unity：`Library`、`Temp`、`Obj`、`Logs`、`MemoryCaptures`、`Build`、`Builds` | `Assembly-CSharp.csproj`（npkill：旁边有 `Assets` 与 `ProjectSettings`） | K、N |
| Unreal：`Binaries`、`Build`、`Saved`、`DerivedDataCache`、`Intermediate` | `*.uproject` | K、N |
| Godot：`.godot`、`.import` | `project.godot` | K、N |
| Zig：`zig-cache`、`.zig-cache`、`zig-out` | `build.zig` | M、N、K |
| Terraform：`.terraform`、`.terragrunt-cache` | `.terraform.lock.hcl` | M、N、K |
| `elm-stuff`、`.cpcache`、`.xwin-cache`（Cargo） | — | N、K |
| React Native：`android/build`、`android/.gradle`、`ios/build`、`ios/DerivedData`、`ios/Pods` | `package.json` + `ios/` 或 `android/` | K |
| Lean：`<ws>/.lake/packages/<name>/.lake/build` | `lakefile.lean`/`lakefile.toml` + `lake-manifest.json` | M |
| 任何含合法 `CACHEDIR.TAG` 的目录 | 首行 `Signature: 8a477f597d28d172789f06886806bc55`，且名字是目标名或标签写明 cargo/SwiftPM 创建 | M |

**通用守卫（建议全部照搬）**：Git 跟踪了其中任何文件或含嵌套 `.git` → 保护（用真实 git：`$(xcode-select -p)/usr/bin/git ls-files`，没有开发者工具时视为未知=保护）；被进程打开、作为 cwd、或被 `~/Library/LaunchAgents/*.plist` 的 `Program`/`WorkingDirectory`/`ProgramArguments`/`PATH`/`PYTHONPATH`/`VIRTUAL_ENV`/`NODE_PATH` 引用 → 保护；**最近 7 天有改动的只列出不勾选**（M、CC；N/K 用 `--older-than`/`-o` 过滤；“最后修改”取项目内最新文件 mtime，跳过 `node_modules`、`.git`、`coverage`、`dist`、符号链接）；扫描时修剪 `.git`、`Library`、`.Trash`、`Applications`、dataless 目录，不跟随符号链接；npkill 的“敏感路径”（`~/.config`、`~/.local/share`、`~/Library`、`~/.cache`、`$HOME` 下除 `.npm`/`.pnpm` 外的隐藏顶层目录、`/Applications/*.app/` 内部）默认隐藏；永不进入 `.git .svn .hg .Trash .Trashes .Spotlight-V100 .fseventsd .nvm .rvm .rustup .pyenv .rbenv .asdf .deno .volta .bun .vscode .idea`；云同步目录（iCloud、`~/Library/CloudStorage`、Dropbox、OneDrive、坚果云等）默认排除。扫描根：M 默认 `~/www ~/dev ~/Projects ~/GitHub ~/Code ~/Workspace ~/Repos ~/Development ~/Developer`（+ AI worktree 目录）；CC 默认 `~/Projects ~/Code ~/dev ~/GitHub ~/Workspace`。建议：**整个功能为 B**（按项目分组，>7 天未改动的预选，近期的不选）。

### 5.19 大文件 / 旧文件 / 重复文件 / 相似照片（规则摘要）

| 功能 | 各家规则 | 建议 |
|---|---|---|
| 大文件 | L：`mdfind "kMDItemFSSize > 52428800"`（>50MB），排除 `~/Library`、`/Library`、`~/.Trash`、`.app`/`.framework`/`.photoslibrary`；C、B：≥50MB；Cleaner One Pro：≥10MB；M analyze：最大 20 个 ≥1MiB 文件 + Spotlight ≥100MiB | B（永不默认勾选；按大小档 + “最后打开时间”档筛选；包作为整体；不要依赖 Spotlight 是否开启） |
| 旧文件 | L：最后访问时间档（1 周 … 2 年）；C：按访问日期分组；B：按 Last Opened 排序；M：`~/Downloads` 90 天以上提示 | B（用 `kMDItemLastUsedDate`，缺失时退回 `contentAccessDate` 并标注不可靠） |
| 重复文件 | L：>200KB，大小分组 → 前 10MB 的 MD5 → >10MB 再全量 CRC32；包作为整体（照片图库除外）；跳过 `.git`/`.svn` 仓库内文件；C：>100KB；B：可设跳过小文件、忽略目录/扩展名、**目录优先级规则** | B；**必须识别 APFS 克隆**（同一 `fileContentIdentifierKey`/`ATTR_CMNEXT_CLONEID` 的“重复”删除后不释放空间），硬链接只算一次 |
| 重复文件自动选择 | L：文件名带 ` Copy`/` copy`/`的副本`/末尾“空格+数字”的视为副本；只剩一个非副本则保留它，否则保留**修改时间最新**（并列取创建时间最新）；C：Smartly / Oldest / Newest；Gemini 2：自动选中 Downloads、Desktop 中的副本，不选 Documents，永远保留原件；B：用户设定文件夹优先级 | 组合：先按位置优先级（Documents/Pictures > Desktop > Downloads），再按“副本”命名，再按时间；**照片图库内的项交给 Photos 处理** |
| 相似照片 | L：同一分钟拍摄分组 + 50×50 灰度指纹，相似度 >0.88；C：>100KB，绿点标记建议保留的一张，选择 Smartly/Oldest/Newest/Smallest/Largest；Cleaner One Pro：另识别模糊照片、截图 | B；用 Vision `VNGenerateImageFeaturePrintRequest` 做特征距离；Photos 图库只能通过 PhotoKit 删除（进“最近删除”） |

### 5.20 App 包瘦身（多语言 .lproj / 通用二进制）

| 规则 | 来源（默认） | 建议 |
|---|---|---|
| 删除非首选语言 `*.lproj` | L：`/Applications` 下全部 App（**默认勾选**），保留系统首选、`en`、`zh*`，跳过 `com.apple*`、Xcode、`com.microsoft*`、1Password、IINA、含 `Contents/PlugIns` 的 App；P：按 App 手动（**永不删 `Base.lproj`**），进废纸篓；C：Language Files（默认，忽略列表预填系统语言，MAS 版无此功能）；M：无此功能 | **X（默认不提供）**；若做也只能是高级选项（理由见 9.1） |
| 移除通用二进制中的非本机架构 | L：代码存在（服务端规则启用），macOS 13 起因大量 App 损坏而移除（issue #40）；P：原地覆盖、无备份、不重签；M `mo slim`：只处理用户自有 Developer ID App，暂存副本验证签名与 Gatekeeper 后替换，原件进废纸篓；C：Universal Binaries（不自动选，MAS 版无） | **X（默认不提供）**；若做必须照搬 Mole 的暂存验证流程 |

### 5.21 已删除 App 的残留（孤儿文件）

| 工具 | 扫描位置 | 判定“App 已不存在” | 默认 |
|---|---|---|---|
| Lemon | XML 指定目录（典型 `~/Library/Preferences` 中以 bundle id 命名的 plist）；残留缓存来自 `~/Library/Caches`、容器 Caches 中归属不到任何 App 的目录 | `NSWorkspace absolutePathForAppBundleWithIdentifier` 对 bundle id 及其逐级父域都解析不到；任何已安装 App 的 bundle id 前两段（厂商前缀）匹配则不判为残留 | 列出 |
| Pearcleaner | `~/Library/` 下 15 个标准目录、`/Users/Shared/Library/Application Support`、`/Library/` 下 6 个目录的**直接子项** | 规范化路径不包含任何已安装 App 的 bundle id / 名称 / entitlement 令牌（≥5 字符），且不命中 skipReverse 等跳过列表 | **不选**（首次有准确性警告；支持“排除”“关联到 App”） |
| Mole | `~/Library/Caches/{com.*,org.*,net.*,io.*}`、`~/Library/Logs/{com.*,org.*,net.*,io.*}`、`~/Library/Saved Application State/*.savedState`（每处最多 100 项；**不扫** Containers、Group Containers、Application Scripts、LaunchAgents）；sudo 时扫 `/Library/LaunchDaemons`、`/Library/LaunchAgents`、`/Library/PrivilegedHelperTools` | 不在已安装证据中（`/Applications`、`/System/Applications`、`~/Applications`、两个 Caskroom、Setapp 目录下所有 `.app` 的 bundle id + 运行中 App + LaunchAgent 名）；**30 天内无任何修改**；`mdfind "kMDItemCFBundleIdentifier == '<id>'"` 为空；删除前再查一遍（含 `.helper/.daemon/.agent/.xpc/.service` 的父 id）；未知=已安装 | 默认删除（永久） |
| Nektony | “Remains” 列表，按创建它的 App 名分组 | 闭源 | 列出 |
| CleanMyMac | Applications › Leftovers › Leftover Files | 闭源 | 列出 |

建议：B（默认不勾选），判定规则取 Mole 的“多重证据 + 30 天未动 + Spotlight 也查不到”，再加 Pearcleaner 的“排除 / 关联到 App”交互；**不要扫 Containers / Group Containers 做孤儿判断**（macOS 27 默认拒绝访问且误判代价大）。

---

## 6. 永不删除 / 安全排除清单（汇总）

> 合并 Lemon 过滤器、Pearcleaner 跳过列表、Mole `should_protect_path` / 保护名单 / 安全白名单，以及第 9 章的事故教训。建议实现为“保护规则优先于一切清理规则”，并且在**扫描时、展示前、删除前**各检查一次（Mole 的做法）。

### 6.1 关键路径（任何模式、任何权限下都不删除）

- **整棵树**：`/System`、`/bin`、`/sbin`、`/usr`（`/usr/local` 的子项除外）、`/dev`、`/etc`、`/private/etc`、`/var/db`、`/private/var/db`（仅允许 6.9 列出的子项）、`/var/audit`、`/private/var/audit`、`/private/var/root`、`/Library/Apple`、`/Library/Extensions`、`/Library/Keychains`、`/Applications/Finder.app`、`/Applications/Safari.app`、`/Users/Guest`、`/System/Volumes/Preboot/**`（如 Cryptex 中的 `PasswordManagerBrowserExtensionHelper`）、`/Library/SystemExtensions`。
- **根本身不可删（子项可按规则处理）**：`/`、`/Library`、`/Library/Application Support`、`/Applications`、`/Volumes`、`/Network`、`/cores`、`/home`、`/net`、`/tmp`、`/opt`、`/opt/homebrew`、`/Users`、`/Users/Shared`、每个 `/Users/<name>`、`/private`、`/private/tmp`、`/var`、`/private/var`、`/private/var/tmp`、`/private/var/folders`；用户目录 `~`、`~/Library`、`~/Documents`、`~/Desktop`、`~/Downloads`、`~/Pictures`、`~/Movies`、`~/Music`，以及 `/Library` 与 `~/Library` 的**直接子目录**（如 `~/Library/Caches` 本身、`~/Library/Logs/DiagnosticReports` 本身）。
- **共享根**（Mole 精确保护）：`~/.cache`、`~/.config`、`~/.local`、`~/.local/bin`、`~/.local/lib`、`~/.local/share`、`~/.local/state`、`~/Library/Unity`、`~/Library/Application Support/Epic`。
- `/System/Volumes/Data/<top>` 按固件链接映射回 `/<top>` 判断；不要同时遍历 `/` 与 `/System/Volumes/Data`（会重复计数）。
- 由 SIP / 签名系统卷保护的 `/System/Applications` 内 App（Safari 位于 Cryptex 中）；属于 root:wheel 的 App Store App 需要特殊处理（见 9.6）。

### 6.2 用户数据与账户存储（X）

- iCloud：`~/Library/Mobile Documents/**`、`~/Library/Application Support/CloudDocs`、`~/Library/Caches/CloudKit/**`、`com.apple.bird`、`com.apple.CloudDocs*`；第三方云盘 `~/Library/CloudStorage/**` 及 `*dropbox*`、`*OneDrive*`、`*GoogleDrive*`、`*box.desktop*`、`*backblaze*`。
- 账户与凭据：`~/Library/Keychains`、`~/Library/Accounts`、`~/Library/Mail`、`~/Library/Calendars`（含 `Calendar Cache*`）、`~/Library/Contacts`、`~/Library/Messages`、`~/.ssh`、`~/.gnupg`、`~/.aws`、`~/Library/Autosave Information`、`/.DocumentRevisions-V100`。
- 照片图库 `*.photoslibrary`（Apple：不要在 Finder 中修改图库内容；非系统图库中的原件只存在于本机）。
- 浏览器 profile 数据：Cookies、Login Data、History、Bookmarks、Local Storage、IndexedDB、Extensions、Preferences、`Service Worker/ScriptCache`、`Service Worker/Database`、`*/Local Extension Settings`、`*/Sync Extension Settings`、`*/Managed Extension Settings`、`*/Extension State`、`*/Extension Rules`、`*/Extension Scripts`；Safari `~/Library/Safari/**`。
- IM 数据库与聊天文件：见 5.5 各 App 的 X 行（`xwechat_files/<wxid>/db_storage`、`all_users`、`Backup`、`radium/users`；企业微信 `Profiles/*/Messages1`；QQ `nt_db`；飞书 `sdk_storage/<uid>/*.db`；钉钉 `DingTalkMac/<数字>_v2`；Telegram `postbox/db`）。
- AI 工具状态：见 5.10（`~/.claude/**`、`~/.codex/**` 指定子项、`~/Library/Application Support/Codex`、`~/.gemini/tmp`、`~/.gemini/antigravity`、`~/.grok/sessions`）。
- 开发者资产：Xcode Archives（默认不选）、`~/Library/Developer/Xcode/UserData`（`IB Support` 除外）、`~/.android/` 根目录（keystore、adbkey、avd）、`~/.m2/settings.xml`、`~/.gradle/gradle.properties`、`~/.cargo/bin`、`~/go/bin`、`~/.docker` 根、`~/Library/Containers/com.docker.docker`、OrbStack 数据、VM 磁盘镜像、Jenkins/本地数据库数据（`$(brew --prefix)/var/{mysql,postgresql@*,redis,lib,run}`）。

### 6.3 名字像缓存、其实不能删（X 或仅 C）

- `~/Library/Caches/JetBrains/<当前版本>`（Local History + 索引）、`~/Library/Caches/Coursier`、`~/Library/Caches/ms-playwright*`、`~/Library/Caches/ms-playwright-mcp`（profile 中仅 Cache 类子目录可删）、`~/Library/Caches/Cypress*`、`~/Library/Caches/camoufox*`、`~/.cache/puppeteer`、`~/Library/Caches/pypoetry/virtualenvs*`、`~/Library/Caches/pdm/{packages,plugins}*`、`~/Library/Caches/pnpm/dlx*`、`~/.yarn/berry/cache`、`~/Library/Caches/llama.cpp`、`~/Library/Caches/Buzz`、`~/Library/Caches/kitty`、`~/Library/Caches/org.R-project.R/R/renv/*`、`~/Library/Caches/tealdeer/tldr-pages`、`~/Library/Caches/tlrc`、`~/.jupyter/runtime`、`~/.prometheus/data`。
- Mole 名单中的“缓存名目录存放二进制或状态”：`~/Library/Caches/{cua-driver,org.zellij-contributors.zellij,docker-secrets-engine,app.cotypist.cotypist,com.displaylink.displaylinkuseragent,com.lasersoft-imaging.silverfast9,com.lasersoft-imaging.silverfast-9-installer,com.apple.containermanagerd,com.apple.homed,com.apple.ap.adprivacyd,familycircle,com.apple.homekit,com.apple.workflowkit.backgroundshortcutrunner.shortcutssandboxcache,com.apple.siriactionsd.shortcutssandboxcache,gippseudonymousid,cctclearcutlogger}`、`~/Library/Caches/Adobe *`、`~/Library/Caches/* Adobe*`。
- 存放用户文件的“Caches”：QQ 旧版 `…/com.tencent.qq/Data/Library/Caches/{Images,Files,Videos}`、企业微信 `Profiles/<id>/Caches/Files/<YYYY-MM>/…`、Apple Podcasts 群组容器 `Library/Cache`（下载的节目）、Spotify 离线曲库、QQ 音乐 `iDownloadProxy`。
- 编译模型缓存：任何以 `com.apple.e5rt.e5bundlecache` 结尾或直接包含它的目录。
- 许可证缓存：`/private/var/folders/*/C/{com.native-instruments*,com.avid.mediacomposer*,com.paceap.eden.iloklicensemanager*}`；音频插件与许可：`/Library/Audio/Plug-Ins/{Components,VST,VST3}`、`*/Library/Application Support/iZotope`、`/Library/Application Support/LaserSoft Imaging`、`*/Library/Preferences/com.native-instruments*`、`com.avid.mediacomposer*.plist`、`com.fabfilter.*.plist`、`com.paceap.*.plist`。
- 壁纸 / 音频：`~/Library/Application Support/com.apple.idleassetsd`、`~/Library/Application Support/com.apple.wallpaper`（含 `aerials`）、`*com.apple.coreaudio*`、`*com.apple.audio.*`、`*coreaudiod*`。

### 6.4 Apple 系统组件（按名称保护）

- Mole：basename 为 `com.apple.*` 的**目录本身**不删（但对 5.2 中列出的少数 Apple 组件缓存只删其子项）；另保护 `loginwindow`、`dock`、`systempreferences`、`finder`、`safari`、`org.cups.*`、`backgroundtaskmanagement*`、`keychain*`、`security*`、`bluetooth*`、`wifi*`、`network*`、`tcc`、`notification*`、`accessibility*`、`universalaccess*`、`HIToolbox*`、`GlobalPreferences`、`.GlobalPreferences`；`~/Library/Preferences/com.apple.dock.plist`、`com.apple.finder.plist`；`*systemsettings*`、`*systempreferences*`、`*controlcenter*`、`*com.apple.settings*`、`*com.apple.notes*`；`*/byhost/com.apple.bluetooth.*`、`*/byhost/com.apple.wifi.*`、`*/library/preferences/com.apple.networkextension*.plist`；Dock 的 `desktoppicture.db`（Mole #999 删除后壁纸预览损坏）。
- Lemon：`com.apple.dock`、`com.apple.dock.iconcache`、`com.apple.appstore`、`com.apple.FontRegistry`、`com.apple.LaunchServices-*`、`com.apple.Safari`、`com.apple.IconServices`、`com.apple.Spotlight`、`~/Library/Caches/Metadata/`、`~/Library/Caches/com.apple.appstoreagent`、`~/Library/Caches/com.apple.preference.desktopscreeneffect.desktop/`、含 `Desktop Pictures`、`ColorSync`、`Aerial` 的路径；Logic Pro 全家（`Logic Pro`、`com.apple.logic`、`com.apple.STMExtension`）。
- Mole 安全白名单：`~/Library/Caches/com.apple.FontRegistry*`、`~/Library/Caches/com.apple.spotlight*` / `Spotlight*`、`~/Library/Caches/CloudKit*`、`~/Library/Caches/com.apple.finder`。
- Pearcleaner 残留搜索 skipPrefix：`mobiledocuments`、`reminders`、`dsstore`、`comapplepasswordmanager`；孤儿 skipReverse 中的 Apple 令牌（`apple`、`icloud`、`clouddocs`、`mobilesync`、`coresimulator`、`spotlight`、`webkit`、`cloudkit` 等，见 4.2.2）。
- 快照：`com.apple.os.update-*` 永不删除。

### 6.5 安全、网络、输入法、密码管理（按 bundle id / 路径模式保护，清理与孤儿判定都跳过）

- 输入法与键盘：`*inputmethod*`、`*InputMethod*`、`*IME`、`textinput*`、`TextInput*`、`keyboard*`、`inputsource*`、`keylayout*`、`org.pqrs.Karabiner*`、`com.tencent.inputmethod.QQInput`、`com.sogou.inputmethod.*`、`com.baidu.inputmethod.*`、`com.googlecode.rimeime.*`、`im.rime.*`（孤儿判定中 `com.sogou.*` 在 `/Library/Input Methods/SogouInput.app` 存在时保护）。
- 密码管理与 2FA：`com.1password.*`、`com.agilebits.*`、`com.lastpass.*`、`com.dashlane.*`、`com.bitwarden.*`、`com.keepassx.*`、`org.keepassxc.*`、`com.authy.*`、`com.yubico.*`；孤儿永不删：`*1password*`、`*keychain*`、`*bitwarden*`、`*lastpass*`、`*keepass*`、`*dashlane*`、`*enpass*`、`*ssh*`、`*gpg*`、`*gnupg*`。Lemon 注释：误删 1Password 插件后加入排除。
- 代理 / VPN：`com.clash.*`、`ClashX*`、`*clash-verge*`、`mihomo*`、`com.nssurge.*`、`*surge*`、`Shadowrocket*`、`Quantumult*`、`*v2ray*`、`*V2Box*`、`*sing-box*`、`*hiddify*`、`*loon*`（会误伤含 “balloon” 的名字）、`*openvpn*`、`*tailscale*`、`*zerotier*`、`*wireguard*`、`*cloudflare*warp*`、`*1dot1dot1dot1*`、`*amnezia*`、`*nordvpn*`、`*expressvpn*`、`*protonvpn*`、`*surfshark*`、`*windscribe*`、`*mullvad*`、`*privateinternetaccess*`（Mole #1590：曾把运行中代理客户端的数据当孤儿删掉）。
- 终端安全 / MDM（任何 `/private/var/folders/*` 下含这些 id 的路径都不碰；卸载时引导到官方卸载器）：`com.crowdstrike.`、`com.sentinelone.`、`com.sentinel-labs.`、`com.eset.`、`com.jamf.`、`com.jamfsoftware.`、`com.paloaltonetworks.`、`com.cisco.anyconnect`、`com.cisco.secureclient`、`com.alibaba.security.`；以及 Avast、AVG、Malwarebytes、Bitdefender、Intego、Kaspersky、Norton、Trend Micro、TeamViewer、Adobe Genuine Service（`com.adobe.gcclient`）；孤儿系统服务中按厂商令牌保护 mdm、jamf、crowdstrike、sentinelone、carbonblack、defender、eset、sophos、littlesnitch、tailscale、wireguard、protonvpn、nordvpn、mullvad、surge、clash、mihomo、santa、objective-see、kandji、mosyle、addigy、intune 等。
- 屏保：`*Aerial.saver*`、`com.JohnCoates.Aerial*`、`*Fliqlo*`（Lemon 也排除 `Aerial`）。

### 6.6 第三方 App 数据保护名单（Mole `DATA_PROTECTED_BUNDLES`，353 项，清理时跳过，卸载时可删）

按类别：清理工具自身（`com.nektony.*`、`com.macpaw.*`、`com.freemacsoft.AppCleaner`、`com.omnigroup.omnidisksweeper`、`com.daisydiskapp.*`、`com.grandperspectiv.*`）；IDE 与编辑器（`com.jetbrains.*`、`com.microsoft.VSCode*`、`com.sublimetext.*`、`com.apple.dt.Xcode`、`com.panic.Nova`、`abnerworks.Typora` 等）；AI App（`com.todesktop.*`、`Cursor`、`com.anthropic.claude*`、`com.openai.chat*`、`com.openai.codex`、`com.ollama.ollama`、`com.lmstudio.lmstudio`、`com.exafunction.windsurf` 等）；数据库与 API 工具；Git 客户端；终端（`com.googlecode.iterm2`、`net.kovidgoyal.kitty`、`dev.warp.Warp-Stable` 等）；Docker 与虚拟机；系统监控；窗口管理与菜单栏工具；启动器与自动化（Alfred、Raycast、Keyboard Maestro）；笔记（Bear、Obsidian、Notion、Logseq、Evernote…）；设计/音频/3D（`com.adobe.*`、`com.figma.*`、`com.bohemiancoding.*`、`com.autodesk.*`…）；**通讯**（`com.tencent.xinWeChat`、`com.tencent.qq`、`com.alibaba.DingTalkMac`、`us.zoom.xos`、`com.microsoft.teams*`、`com.slack.Slack`、`com.hnc.Discord`、`ru.keepcoder.Telegram`、`net.whatsapp.WhatsApp` 等）；任务管理；文件传输与同步；云盘与备份；远程访问；截图录屏；媒体（`com.spotify.client`、`com.apple.Music`、`com.netease.163music`…）；Firefox/`org.mozilla.*`；科学与安全软件；授权与更新框架（`com.paddle.Paddle*`、`com.setapp.DesktopClient`、`org.sparkle-project.Sparkle*`）。
> 注意：这类“按 bundle id 整体保护”与“按 App 定制只删缓存子目录”是配合使用的——例如微信整体受保护，但 5.5 中列出的日志/内嵌浏览器缓存子目录被显式放行。我们的规则引擎需要支持“保护父目录 + 白名单放行特定子路径”。

### 6.7 卸载器不允许卸载的 App

- Apple 系统 App（Mole `SYSTEM_CRITICAL_BUNDLES`，含 macOS 26 新增的 Passwords、Journal、Games 等）；允许卸载的 Apple App 例外：`com.apple.dt.*`（Xcode 等）、`com.apple.FinalCut*`、`com.apple.Motion`、`com.apple.Compressor`、`com.apple.logic*`、`com.apple.garageband*`、`com.apple.iMovie`、`com.apple.iWork.*`、`com.apple.MainStage*`、`com.apple.Playgrounds`（Lemon 只放行 Keynote、Numbers、Transporter）。
- 安全/MDM/杀毒类：拒绝并指向厂商官方卸载器。
- 清理工具自身；Pearcleaner 跳过 `/Applications/Safari*`、`/Applications/Utilities/*`；AppCleaner 可选“保护 macOS 自带 App”“保护运行中的 App”。

### 6.8 删除前的动态检查（全部满足才删）

1. 属主 App 及其 helper 未运行（未知视为运行）；Chromium `SingletonLock` 无存活进程；
2. SQLite 族（`*.db`/`*.sqlite`/`*.sqlite3` + `-wal`/`-shm`/`-journal`）整体未被打开；**永不单独删除 `-wal` 或 `-journal`**；
3. 未完成下载（`*.download`、`*.crdownload`、`*.part`、`*.incomplete`）未被打开；
4. 路径与所有祖先都不是可疑符号链接，解析后仍在扫描根之内；device/inode 与扫描时一致；
5. 不属于其他用户；特权删除时祖先目录不可被普通用户改写；
6. 不是 dataless（`SF_DATALESS`）的云端占位文件；DMG 未挂载；
7. 不在用户白名单中（白名单条目同时保护祖先与子孙）。

### 6.9 允许在受保护根下清理的子路径（Mole 允许清单）

`/System/Library/Caches/com.apple.coresymbolicationd/data[/**]`、`/private/tmp/*`、`/private/var/tmp/*`、`/private/var/log[/**]`、`/private/var/folders/*`、`/private/var/db/{diagnostics,DiagnosticPipeline,powerlog,reportmemoryexception}[/**]`、`/private/var/db/receipts/*.bom`、`/private/var/db/receipts/*.plist`（我们建议从中去掉 `diagnostics`，见 5.1）。

---

## 7. 卸载残留匹配算法对比

### 7.1 Lemon 卸载器（`localPod/LemonUninstaller/LemonUninstaller/Classes/Manager/LMLocalApp.m`）

- 可卸载 App 来源：`/Applications`、`~/Applications`、`~/Downloads`、`~/Desktop`、`~/Documents`；**不处理 `com.apple*`**（例外：Keynote、Numbers、Transporter）、不处理自身（Lemon Lite 除外）、不处理 CrossOver 生成的 Windows 程序。
- 标识符：显示名、`CFBundleName`、可执行文件名、bundle id，外加内置 `uninstall.xml` 的预置别名（如有道云笔记 → `com.youdao.YoudaoDict`，JetBrains Toolbox → `Toolbox`）；全部**去空格并小写**。
- 名称匹配：整词正则 `\b(名称1|名称2|…)(\..*)?\b`（即“名字”或“名字.任意后缀”）；bundle id 匹配：`\b(\w+\.)?(bundleid)(\..*)?\b`（允许一个前缀段，如 `TEAMID.` / `group.`，允许 `.plist` 等后缀）；**厂商目录**：bundle id 恰为三段时取中段为厂商名（`com.tencent.xinWeChat` → `tencent`），若某目录名 == 厂商名，则在其内部再做名称/bundle id 匹配。
- 搜索目录与匹配方式：

| 目录 | 匹配方式 |
|---|---|
| `/Library/Application Support`、`~/Library/Application Support` | 名称 + bundle id + 厂商 |
| `/Library/Caches`、`~/Library/Caches`、`$TMPDIR`（`.../T`）、`$DARWIN_USER_CACHE_DIR`（`.../C`） | 名称 + bundle id + 厂商 |
| `/Library/Preferences`、`~/Library/Preferences` | bundle id + 名称 |
| `~/Library/Saved Application State` | bundle id |
| `/Library/Application Support/CrashReporter`、`/Library/Logs/DiagnosticReports`、`~/Library/Application Support/CrashReporter`、`~/Library/Logs/DiagnosticReports` | 名称 + bundle id + 厂商，后缀正则 `_(UUID片段\|日期).*` |
| `/Library/Logs`、`~/Library/Logs` | 名称 + bundle id + 厂商 |
| `~/Library/Containers` | bundle id + 从 plist 推导的容器 |
| `/Library/LaunchAgents`、`/Library/LaunchDaemons`、`/Library/StartupItems`、`~/Library/LaunchAgents`、`~/Library/LaunchDaemons` | bundle id + `.plist`（及模糊 `.{1,}\.plist`）；另解析 plist 的 `Program`/`ProgramArguments[0]`：指向 App 包内，或可执行文件的 **Team ID 与 App 相同**才认定归属（跳过 `/usr/bin`、`/bin`、`/usr/sbin`、`/sbin`、`/usr/libexec` 解释器） |
| `/Library`、`~/Library`、`/Users/Shared`、`~/Library/WebKit`（“其它”） | 厂商 + 名称 + bundle id |
| pkg 回执（`pkgutil`）文件清单 | 受保护前缀：`/`、`/Library`、`/Library/Filesystems`、`/Library/Extensions`、`/System`、`/Applications`、`/bin`、`/cores`、`/sbin`、`/usr`、`/Library/PreferencePanes`、`/Library/LaunchAgents`、`/Library/LaunchDaemons`、`~/Library/LaunchAgents`、`~/Library/`、`~/.Trash`、`~/Library/PreferencePanes`（这些目录本身不删） |
| Safari 扩展（`~/Library/Safari/Extensions/Extensions.plist`）、登录项、内核扩展（按 bundle id / 路径卸载）、运行中进程（发信号结束） | 专项处理 |

- 删除：“其它”类移到废纸篓，其余类经 root daemon **永久删除**（`LMFileGroup.m`）。另有 TrashWatch：监控废纸篓，用户把 App 拖进废纸篓时弹出残留清理（类似 AppCleaner SmartDelete）。

### 7.2 Pearcleaner

详见 4.2.1。要点：标识符 = App 名、bundle id、entitlements（application-groups、iCloud 容器 id、内嵌可执行文件名/内嵌 App 名）、Team ID；全部做“只留字母数字 + 小写”规范化后做**相等（Strict）或子串包含（Enhanced/Deep）**匹配；扫描 63 个固定位置 + `~/Library/Application Support` 每个子目录，深度 2–3；Spotlight 补充；**结果全部默认勾选**；删除进废纸篓（`~/.Trash/<App>_<时间戳>/`）并支持 ⌘Z 与 10 条历史。已知误伤：#587 卸载 OpenSCAD 删了 `~/Documents/OpenSCAD`（含用户模型）；#571 卸载 Chrome 删了无关的 “chrome (film simulation)” 文件夹；#506 卸载 Firefox Nightly 清掉了共享的 `~/Library/Application Support/Firefox`（正式版 Firefox 的书签、密码、历史全没了）；#616 把 Apple 受保护的 `com.apple.quicklook.ThumbnailsAgent` 容器移进废纸篓后废纸篓无法清空，需进恢复模式处理。

### 7.3 Mole `mo uninstall`

- **标识符**：bundle id（须匹配 `^[A-Za-z0-9][-A-Za-z0-9]*(\.[A-Za-z0-9][-A-Za-z0-9]*)+$`）；`.app` 文件名（非本地化名）；名称变体（去空格、下划线、连字符、小写、小写去空格、小写连字符、小写下划线）；基础名（去掉尾部 ` (Nightly|Beta|Alpha|Dev|Canary|Preview|Insider|Edge|Stable|Release|RC|LTS|Developer Edition|Technology Preview)`，尾部数字仅当 `CFBundleName` 证明时才去，如 “Alfred 4” → “Alfred”）；bundle id 末段（≥8 字符驼峰且以名字开头）；厂商/产品令牌（倒数第 2、最后一段，≥3 字符）；`CFBundleExecutable`（为 `Electron` 时忽略）；**内嵌 bundle id**（最多 128 个 `*.xpc`、`*.appex`、`Contents/Library/LoginItems/*.app`、`Contents/Preferences/*.app`，排除 `org.sparkle-project.*`）；**归属证明**：容器元数据 `MCMMetadataIdentifier`、NativeMessagingHost JSON 的 `path`、LaunchAgent 的 `Program`/`ProgramArguments[0]` 指向包内、Finder 替身书签、JetBrains `idea.paths.selector`。**不使用** Team ID、Spotlight、`defaults delete`、`tccutil`、`sfltool`。
- **用户级位置（审阅后删除）**：
  - 按名称 `<N>`（≥2 字符）：`~/Library/Application Support/<N>`、`~/Library/Caches/<N>`、`~/Library/Logs/<N>`、`~/Library/Preferences/<N>`、`~/Library/Preferences/<N>.plist`、`~/Library/Saved Application State/<N>.savedState`；插件类：`~/Library/Services/<N>.workflow`、`QuickLook/<N>.qlgenerator`、`Internet Plug-Ins/<N>.plugin`、`Audio/Plug-Ins/{Components/<N>.component,VST/<N>.vst,VST3/<N>.vst3,Digidesign/<N>.dpm}`、`PreferencePanes/<N>.prefPane`、`Input Methods/<N>.app`、`Screen Savers/<N>.saver`、`Frameworks/<N>.framework`、`Contextual Menu Items/<N>.plugin`、`Spotlight/<N>.mdimporter`、`ColorPickers/<N>.colorPicker`、`Workflows/<N>.workflow`、`Address Book Plug-Ins/<N>.bundle`、`Accessibility/<N>.bundle`、`Mail/Bundles/<N>.mailbundle`；`~/.config/<N>`、`~/.cache/<N>`、`~/.cache/<小写N>`、`~/.local/share/<N>`。
  - 按 bundle id：`~/Library/Application Support/<id>`、`~/Library/Caches/<id>`、`~/Library/Logs/<id>`、`~/Library/Saved Application State/<id>.savedState`、`~/Library/Containers/<id>`、`~/Library/Application Scripts/<id>`、`~/Library/Autosave Information/<id>`、`~/Library/WebKit/<id>`、`~/Library/WebKit/com.apple.WebKit.WebContent/<id>`、`~/Library/HTTPStorages/<id>`、`~/Library/HTTPStorages/<id>.binarycookies`、`~/Library/Cookies/<id>.binarycookies`、`~/Library/Preferences/<id>.plist`、`~/Library/Preferences/<id>`、`~/Library/SyncedPreferences/<id>.plist`、`~/Library/Input Methods/<id>.app`、`~/Library/Caches/com.plausiblelabs.crashreporter.data/<id>`、`~/Library/Caches/<id>.ShipIt`、`~/Library/Caches/com.crashlytics.data/<id>`、`~/Library/Application Support/com.bugsnag.Bugsnag/<id>`、`~/Library/Caches/com.apple.nsurlsessiond/Downloads/<id>`、`$(getconf DARWIN_USER_CACHE_DIR)/<id>`。
  - 崩溃/更新器目录（名字 ≥3、非通用词、非 electron）：`~/Library/Caches/SentryCrash/<N>`、`~/Library/Caches/KSCrash/<N>`、`~/Library/Caches/<V>-updater`、`~/Library/Application Support/Caches/<V>-updater`。
  - 有界扫描：`~/Library/{Application Support,Caches,Logs}/<厂商>/<子项>`（厂商令牌匹配目录名，子项匹配名称变体或产品令牌，精确或“前缀 + 空格/-/_/.”，名称 ≥4）；`~/Library/Preferences/ByHost/<id>.*.plist`；`~/Library/{Group Containers,Application Scripts,Containers,Application Support/FileProvider}/*` 中名为 `<id>`、`<id>.*`、`*.<id>`、`*.<id>.*` 的（覆盖 `TEAMID.` 与 `group.` 前缀）；`~/Library/Containers/<UUID>`（`MCMMetadataIdentifier` == id）；`~/Library/Application Support/*/NativeMessagingHosts/*.json`（`path` 指向包内）；`~/Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments/<id>.sfl{2,3,4}`；内嵌 id E 在 `~/Library/{Application Scripts,Application Support/FileProvider,Caches,Containers,HTTPStorages,WebKit}/E`、`Preferences/E.plist`、`Preferences/ByHost/E.*.plist`；`~/Library/LaunchAgents/*.plist`（文件名恰为 `<id>.plist` 或 `Program` 指向包内才算归属；永不 `com.apple.*`）；`~/Library/Logs/DiagnosticReports` 中 `<Exec>{.,_,-, Helper}*.{ips,crash,spin,diag}`；`~/Library/Application Support/CrashReporter/<Name>_*.plist`；`/Applications`、`~/Applications` 中指向该包的 Finder 替身。
  - 产品专属规则：Xcode（DerivedData、各 DeviceSupport、`CoreSimulator/Caches`、`~/.Xcode`；**不取** Archives、UserData、Devices、描述文件）；Android Studio（`~/.android/{cache,build-cache,breakpad}`、`~/Library/Application Support/Google/AndroidStudio<YYYY.N>`；**不取** `~/AndroidStudioProjects`、`~/Library/Android`、`~/.android` 根）；JetBrains（`~/Library/{Application Support,Caches,Logs}/JetBrains/<Name>[YYYY.N]`）；VS Code 稳定版/Insiders 分开；Docker（只取 `~/.docker/buildx`、`~/.docker/scan`）；Claude Desktop（`Claude-3p`；**不取** `~/.claude`、`~/.local/share/claude`）；Raycast；DevEco Studio。
  - 默认预选：`~/Library/Caches/*`、`~/Library/Logs/*` 条目和 Finder 替身总是删除（Spotify、Raycast、MullvadBrowser、Buzz 的缓存除外，视为个人数据）；其余视为“个人数据”，**默认只预选以 App 自身标识命名的数据**（叶子为 `<id>`、`<id>.plist`、`<id>.binarycookies`、`<id>.savedState`，位于 Preferences、Saved Application State、HTTPStorages、Cookies、Application Support、WebKit、Containers、Application Scripts 或 `/var/folders/*/*/{C,T}` 下）；`--with-data` 全选、`--keep-data` 全不选；**永不预选** `~/Library/Group Containers/*`、浏览器 profile 根、模拟器/游戏数据、CrossOver、UTM、Whisky 等。
- **系统级位置（只展示、从不删除）**：`/Library/Application Support/<Name|id>`、`/Library/LaunchAgents/<id>.plist`、`/Library/LaunchDaemons/<id>.plist`、`/Library/Preferences/<id>.plist|<Name>|<Name>.plist`、`/Library/Receipts/<id>.{bom,plist}`、`/Library/Frameworks/<Name>.framework`、`/Library/Internet Plug-Ins/<Name>.plugin`、`/Library/Input Methods/<Name|id>.app`、`/Library/Audio/Plug-Ins/…`、`/Library/QuickLook/<Name>.qlgenerator`、`/Library/PreferencePanes/<Name>.prefPane`、`/Library/Screen Savers/<Name>.saver`、`/Library/Caches/<id|Name>`、`/Library/Extensions/<Name>.kext`、`/Library/StartupItems/<Name>`、`/Library/Logs/<Name|id>`、`/Library/{Application Support,Caches,Logs}/<厂商>/<子项>`、`/Users/Shared/*`（≥5 字符）、`/Library/PrivilegedHelperTools/<id>*`、`/private/var/db/receipts/<id>*`、BOM（`lsbom -f -s`）中的 LaunchAgent/Daemon/Helper/回执路径；`/Library/SystemExtensions` 中的 `*.systemextension`、`*.dext` 只提示到系统设置移除。
- **匹配方式**：精确（模板）；bundle id 边界（`<id>`、`<id>.*`、`*.<id>`、`*.<id>.*`）；名称变体前缀 + `" "`/`-`/`_`/`.`；版本化（名字 + `YYYY(.N)+`）；**子串只用于** `*<Name>*.plist` 的启动项探测（仍需归属证明）和 Raycast。**通用词黑名单**（不能单独作为名字匹配）：music, notes, photos, finder, safari, preview, calendar, contacts, messages, reminders, clock, weather, stocks, books, news, podcasts, voice, files, store, system, helper, agent, daemon, service, update, sync, backup, cloud, manager, monitor, server, client, worker, runner, launcher, driver, plugin, extension, widget, utility。最小长度：名称模板 ≥2、厂商嵌套 ≥4、`/Users/Shared`/启动项名称探测/helper ≥5、bundle 末段 ≥8。
- **兄弟安装 / 共享 bundle id 守卫**：同名基础 App（如稳定版与 Nightly）仍安装时，丢弃叶子等于基础名的候选；扫描 `/Applications`、`~/Applications`、`/System/Applications`、输入法目录、Setapp、PlayCover、两个 Caskroom、`/Volumes/*` 与 pkg 回执中的 App，若存在“共享残留”的兄弟（id 相同、一个是另一个加 `.` 后缀、同 JetBrains selector、去版本号后 `.app` 名相同）**或结果未知**，则只删 `.app` 本体，不删任何残留、不退出 App、不 bootout helper；执行前重扫并与预览指纹比对，有差异则放弃该 App。
- **启动项与登录项**：只对归属的 `~/Library/LaunchAgents` plist 执行 `launchctl unload`（5s）后移入废纸篓；对 `Contents/Library/LoginItems/*.app` 执行 `launchctl bootout gui/<uid>/<helper_id>`；用 System Events 删除同名登录项；`lsregister -u <app>` + `lsregister -gc`（从不 `-r`）；用 PlistBuddy 移除 Dock 图标后 `killall Dock`；BTM 记录不动；PrivilegedHelperTools 只展示。
- **pkg 回执**：`pkgutil --pkgs` + `pkgutil --files`（非 `com.apple`）用于发现装在 `/usr/local`、`/opt` 下的 App；回执只展示，**从不 `pkgutil --forget`**。
- **Homebrew Cask**：按 realpath 位于 Caskroom、Caskroom 查找、符号链接、`brew list --cask` 名称四种方式识别；执行 `brew uninstall --cask <token>`（**不加 `--zap`**），按 App 大小 300/600/900s 超时；之后后台 `brew autoremove`。
- **运行中 App**：列表标 `[Running]`；依次 `osascript -e 'tell application id "<id>" to quit'`（等 2s）→ `pkill -x <exec>` → `pkill -9 -x` → （已缓存 sudo 时）`sudo pkill -9 -x`；拒绝结束 Finder、Dock、loginwindow、WindowServer、SystemUIServer、launchd、coreaudiod、NotificationCenter、ControlCenter、Spotlight；Electron App 只发退出事件。
- **删除**：App 与用户级残留默认进废纸篓；sudo 项经 root 所有的 `/Library/MoleTrashStaging/item.XXXXXX` 中转；`/Applications/*.app` 与容器类直接 `mv -n` 进 `~/.Trash`，其余用 `trash` CLI，最后才用 Finder。

### 7.4 AppCleaner（FreeMacSoft）/ App Cleaner & Uninstaller（Nektony）

闭源，未公开匹配算法。可观察到的行为：AppCleaner 拖入即列出关联文件、SmartDelete 监视废纸篓、可撤销上次删除、3.7 改进了 `Application Scripts` 的搜索、检测 DMG 中的 App 时改为提议删除 DMG；Nektony 有按类别的文件树（含 Cookies、Crash Reports、Login Items、Dock Icon、Supported Document Types）、“非标准目录”搜索、同厂商 App 分组、Reset（保留可执行文件）、Remains（已删 App 残留）、默认移到废纸篓且有删除历史。

### 7.5 对比与建议算法

| 维度 | Lemon | Pearcleaner | Mole | 建议 |
|---|---|---|---|---|
| 主键 | 名称、可执行名、bundle id、厂商名（3 段 id 的中段） | 名称、bundle id、entitlements 令牌、Team ID | bundle id、名称变体、内嵌 bundle id、归属证明 | bundle id + 内嵌 bundle id + entitlements（app group / iCloud 容器）+ Team ID（仅作为归属证明，不做模糊匹配键） |
| 匹配 | 整词正则（名字或名字.后缀；`(\w+\.)?bundleid(\..*)?`） | 规范化后相等（Strict）/ 子串（Enhanced/Deep） | 模板精确 + id 边界 + 名称前缀分隔符；子串仅限启动项探测 | 精确 / id 边界为主；名称匹配只做“前缀 + 分隔符”且排除通用词、最小长度 ≥4 |
| 搜索范围 | Library 标准目录 + `/Library`、`/Users/Shared`、`~/Library/WebKit`、pkg BOM | 含 `~`、`~/Documents`、`~/Desktop`、`/Applications`（两层） | 只在 Library 标准位置 + 少量 dotfile 模板，**从不扫 Documents/Desktop** | 不扫用户文档区；系统级只展示或经特权 helper 逐项确认 |
| 默认勾选 | 全部列出（root daemon 永久删） | **全部预选** | 缓存/日志预选，其余只预选“以自身 id 命名”的数据 | 采用 Mole：高置信（id 精确/归属证明）预选，名称匹配不预选，Group Containers 永不预选 |
| 启动项 | plist `Program` 在包内或 Team ID 相同 | 不 unload 直接移走 | 归属证明 + unload/bootout | 采用 Mole + Lemon 的 Team ID 证明；系统扩展/网络扩展只引导 |
| 共享组件 | 同厂商前缀保护（残留扫描） | 无（`jetbrains`、VS Code 规则会误伤兄弟 App） | 兄弟安装守卫、未知即只删本体 | 必须有兄弟守卫：Microsoft AutoUpdate、Google Keystone、Adobe 共享组件、`UBF8T346G9.*`、`com.electron.lark`（飞书与 Lark 共享） |
| 删除 | 永久（root）/“其它”进废纸篓 | 废纸篓 + 撤销历史 | 废纸篓（失败不降级） | 废纸篓 + 操作历史；App Store App 为 root:wheel，需用 `NSWorkspace.recycle` 或 Finder 并申请“App 管理”权限 |

---

## 8. UX 与安全模式

### 8.1 默认勾选策略

| 产品 | 默认勾选 | 默认不勾选 / 只提示 |
|---|---|---|
| CleanMyMac | 系统/用户缓存与日志、语言文件、损坏的登录项/偏好设置、废纸篓、邮件附件（除修改过的）、Xcode Junk（除模块缓存和 Archives）、iOS 备份（除最新）、Document Versions（只选间隔 <4 小时的中间版本） | Gradle 缓存、Universal Binaries、Deleted Users；**My Clutter（大文件、重复、相似照片、下载）永不自动勾选** |
| BuhoCleaner | Flash Clean 的默认分类集合（可在偏好设置中改，有“恢复默认”） | 选择默认集合以外的项会弹确认 |
| Lemon | 系统缓存/日志、无用语言、iOS 照片缓存、IPSW、Xcode 缓存与 DerivedData、浏览器缓存 | 废纸篓、下载、iOS 备份、Xcode DeviceSupport/Archives/模拟器、邮件附件；IntelliJ/Android Studio/PhpStorm 首次扫描取消勾选 |
| Mole | `mo clean` 全部规则（无勾选 UI），靠运行守卫与白名单；`mo purge` 只预选 >7 天未改动的 | `mo installer` 不预选；大文件/快照/工具链只提示 |
| Pearcleaner | App 残留全选、PKG 文件全选 | 孤儿、开发环境、Lipo、插件、手动语言 |
| DevCleaner | DeviceSupport（每个 OS 保留最新）、旧设备日志（保留最新） | Archives、DerivedData、文档缓存 |
| CleanMyMac CLI / npkill / kondo | CLI `purge` 预选 >7 天的产物 | npkill/kondo 无预选，逐项确认 |

**结论**：可再生且属主未运行的“纯缓存”默认勾选；任何“最新一份”（最新备份、最新 DeviceSupport、最早/最新文档版本）、用户创作内容、需要重新下载 GB 级数据的项（Gradle、模块缓存、模型）、以及大文件/重复/照片/下载/安装包，一律默认不勾选。

### 8.2 永久删除 vs 废纸篓

| 永久删除 | 进废纸篓 |
|---|---|
| Lemon 直销版（root daemon；“其它”类与安装包除外）、Lemon 大文件与重复文件（未获 Finder 自动化授权时）、Mole `clean`/`purge`/`installer`/`optimize`、DaisyDisk（理由：空间要真正释放；删除后 5 秒可取消）、CleanMyMac My Clutter（照片图库项进“最近删除”）、Cleaner One Pro、DevCleaner、npkill（`rm -rf`）、kondo | Pearcleaner（所有操作，带撤销与历史）、Mole `uninstall`/`analyze`/`slim`、Lemon 大文件与重复文件（已获 Finder 自动化授权时，`recycleURLs`）、GrandPerspective（删除默认禁用）、OmniDiskSweeper、Nektony（默认，可切换永久，删除历史可恢复）、AppCleaner（可撤销）、Gemini 2 |

建议：缓存类直接删除（进废纸篓等于没释放，还会让用户困惑）；用户文件、App、残留、安装包、大文件、重复文件进废纸篓（并在结果页提示“清空废纸篓后才会释放 X GB”），或做 App 自己的可恢复隔离区 + 操作历史（Pearcleaner、Nektony 模式）。注意 `mv` 进 `~/.Trash` 不会带“放回原处”元数据，应使用 `FileManager.trashItem(at:resultingItemURL:)` 或 `NSWorkspace.recycle`。

### 8.3 运行中 App

- CleanMyMac：Safety Database 列出必须全部退出才能清缓存的 App（Safari、Chrome、Electron 系、JetBrains），征得同意后退出、清理后重新打开。
- Mole：`clean` 从不退出 App，属主在运行就整族跳过并显示 “Skipped while active”；`uninstall` 才逐级退出（AppleScript quit → `pkill` → `pkill -9` → `sudo pkill -9`），系统进程拒绝结束。
- Lemon：列出“需谨慎”项，确认后 `NSRunningApplication.terminate()` 并轮询；超时则把 App 拉到前台。
- Pearcleaner：卸载前直接 `terminate()` 同 bundle id 进程，不提示、不等待（反例）。
- DevCleaner：Xcode 运行时弹警告；AppCleaner：可选“保护运行中的 App”。
- 建议：清理默认跳过运行中 App 的缓存并在结果中说明；提供“退出并清理”按钮（优雅退出，等待，失败则放弃而不是强杀），清理后可选重新打开。

### 8.4 完全磁盘访问（FDA）引导

- 检测方式：Pearcleaner 读 `~/Library/Containers/com.apple.stocks`、`~/Library/Safari`、`~/Library/Mail`；Mole 读 `~/Library/Safari/LocalStorage`、`~/Library/Mail/V10`、`~/Library/Messages/chat.db`（三态：已授权/未授权/未知）；MacPaw PermissionsKit 读 `~/Library/Safari/CloudTabs.db`、`~/Library/Safari/Bookmarks.plist`、`~/Library/Application Support/com.apple.TCC/TCC.db`、`/Library/Preferences/com.apple.TimeMachine.plist`。**macOS 27 起 App 不能再直接访问本地 TCC 数据库（90775556），用 TCC.db 探测已不可靠**。
- 引导：CleanMyMac 在 Assistant 中给出“允许完全磁盘访问”建议（Big Sur 11.4+/Monterey 需为 3 个组件分别授权）；BuhoCleaner 横幅 + “Grant Access” → 勾选后“退出并重新打开”；DaisyDisk 让用户把弹跳的 App 图标拖进列表并强调“只读元数据”；Nektony 有 Disk Access 标签页；Pearcleaner 用红色工具栏徽标 + 底部浮层，**不强制**；深链 `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`。
- **macOS 27.3（RC）变化**（已核对 Apple 发布说明）：FDA 授权流程改为鼓励“只授予特定文件夹”，Apple 要求开发者“make sure apps can gracefully handle having access to only a limited set of folders”；已有授权继续有效。据 TidBITS / Eclectic Light 报道：App 不能自行加入列表，用户需点 “+”；默认选项为 “Choose Folders”；`Privacy_AllFiles` 深链只能打开“隐私与安全性”顶层；`~/Library/Caches` 不能作为文件夹授权范围。→ **单一的“有/没有 FDA”判断已过时**，需要按路径检测可读性。
- 建议：首次启动做“按能力”的权限页（缓存清理 / 邮件附件 / 废纸篓 / 其他 App 容器分别说明需要什么权限），不可读的路径在结果中显示“被 macOS 隐私保护拦截”而不是静默变少，**绝不循环触发授权弹窗**（Mole #778）。

### 8.5 管理员权限

- CleanMyMac：按需安装特权 Helper（首次执行系统缓存/日志、语言文件、Xcode 文件、维护脚本、卸载 MAS App 时输入管理员密码），平时不活动，可 “Deauthenticate” 移除；MAS 版没有。
- BuhoCleaner：`/Library/PrivilegedHelperTools/com.drbuho.BuhoCleaner.PrivilegedHelper`，首次需要时安装。
- Pearcleaner：`SMAppService.daemon` 注册 helper（需在“登录项”中批准；只接受同证书调用方），否则退回已废弃的 `AuthorizationExecuteWithPrivileges`（每批弹一次密码）；helper 暴露 `bash -c`，属于过宽接口。
- Lemon：常驻 root daemon；issue #148 曾报告其 XPC 监听器接受任意连接（代码注释 “TODO: xpc authorization”）并暴露 `bash -c`，2026-09 修复。CleanMyMac X 也有过 helper 漏洞 CVE-2019-5011。
- Mole：CLI 用 `sudo`（可配置 Touch ID），sudo 会话保持；特权删除有“可变祖先”检查。
- 建议：`SMAppService` 注册的 helper，**只暴露窄动词**（如“删除这个规则 ID 匹配到的这条路径”，helper 端再次校验规则与保护名单），校验调用方签名（代码签名要求 + Team ID），无任意路径删除、无 shell；特权进程绝不在用户目录下创建文件（Mole #158）。

### 8.6 重复文件自动选择

见 5.19。CleanMyMac：Smartly / Oldest / Newest（相似照片另有 Smallest / Largest，并用绿点标出建议保留的那张）；BuhoCleaner：用户设定文件夹优先级；Gemini 2：Downloads、Desktop 中的副本自动选，Documents 不选，原件永远保留，并从用户的选择中学习规则；Lemon：副本命名规则 + 最新修改时间；Cleaner One Pro：按内容识别原件。

### 8.7 磁盘可视化

| 产品 | 形式 | 值得借鉴的细节 |
|---|---|---|
| DaisyDisk | 旭日图（Sunburst） | 小项合并为 “smaller objects”；删除线标记外部变化；紫色=需管理员扫描；虚拟 “hidden space” 项拆成 purgeable / 其它 APFS 卷 / 快照 / still hidden；底部 Collector 暂存区 + 5 秒取消；克隆与硬链接只计一次 |
| CleanMyMac Space Lens | 气泡图 + 左侧排序列表 | 悬停联动高亮；面包屑与前进后退；容量条显示已用/可用/可清除/已选；系统项不可选；“Review and Remove” 确认表；云盘同样展示 |
| GrandPerspective | Treemap | 规则化过滤/遮罩；删除默认禁用；重扫对比 |
| BuhoCleaner | 列表 + 当前层 treemap 方块 | 悬停出现勾选框 |
| Lemon | Treemap + 可下钻列表 | 悬停气泡 |
| OmniDiskSweeper | Finder 式分栏、按大小排序 | 极简 |
| Mole analyze | TUI 列表 | 构建产物 🧹 标记；>90 天未访问提示；Top 文件；快照数量；删除总是进废纸篓 |

建议：Treemap 或旭日图 + 同步的排序列表；以**分配大小**计；单独展示“可清除空间（macOS 估算）”“本地快照”“隐藏/无权限”三类虚拟节点；删除先进入暂存区（Collector）再统一确认。

### 8.8 其它模式

- **忽略/保护列表**：CleanMyMac 每个分类一个 + 全局；Mole 白名单（字面量同时保护祖先与子孙）；Nektony Skip List；BuhoCleaner 排除扫描列表；Cleaner One Pro“锁定”大文件。
- **预览与执行一致**：Mole #2039 的教训——实际执行只能删除预览中展示并被勾选的条目，执行前对每条重新校验。
- **操作历史 / 撤销**：Pearcleaner `UndoHistory.json`（最近 10 次）；Mole `operations.log` + `mo history --json`；Nektony 删除历史。
- **AI 解释**：CleanMyMac “Smart Insights”、Nektony “AI App Summary”（macOS 26+ Apple Intelligence）解释陌生文件/App——可作为差异化点。
- **监视废纸篓**：AppCleaner SmartDelete、Pearcleaner Sentinel、Lemon TrashWatch、Nektony、CleanMyMac Health Monitor：App 被拖进废纸篓时提示清理残留。

---

## 9. 已知坑与用户投诉

### 9.1 删除语言文件 / 瘦身通用二进制

- **Apple 规则（TN2206）**：签名密封 bundle 内“几乎所有文件”，“签名后应视为只读，修改后必须重新签名”；但有两个明确例外：“删除 `Contents/Resources` 内 `.lproj` 目录中的文件不会使签名失效（新增或修改会）”“从通用二进制中删除某个架构的 Mach-O 切片也不会使签名失效”。例外很窄：签名规则文件（`_CodeSignature/CodeResources` 的 `rules2`）里 `^Resources/.*\.lproj/` 是 optional，但 `^Resources/Base\.lproj/` 是必需的；嵌套代码（Frameworks、PlugIns、XPCServices、Helpers、LoginItems）各有签名；`Resources` 下的 Mach-O 工具、dylib 被内容哈希密封，瘦身它们会破坏外层签名。https://developer.apple.com/library/archive/technotes/tn2206/_index.html
- **实际事故**：Lemon issue #40（macOS 13）“清理通用二进制文件”后 Chrome、Firefox、微信、QQ、Telegram、iTerm2、Keynote、Pages、Numbers、Sketch、Surge、WireGuard、SetApp 等提示“已损坏或不完整”，只能重装，有用户重装微信后丢失聊天记录；5.1.1 起在 macOS 13 上移除该功能（https://github.com/Tencent/lemon-cleaner/issues/40 、#46）。Pearcleaner #575（macOS 26.5）：Lipo 只按 CPU 类型保留切片，丢掉了 arm64e，导致 Xcode、clang、git 报 “incompatible architecture (have 'arm64', need 'arm64e')”，codesign 报 “a sealed resource is missing or invalid”（https://github.com/alienator88/Pearcleaner/issues/575）。CleanMyMac X 删除 Android Studio 的 ja/ko/zh `.lproj` 后 App 能启动，但之后**每次更新都失败**（JetBrains 补丁程序要求文件逐字节一致）（https://github.com/ernest0vm/android-studio-lang-fix）。Monolingual FAQ：Adobe App 缺语言文件拒绝启动、Office 2008 更新器在删架构后失败（https://ingmarstein.github.io/Monolingual/faq.html）。Lemon 自己的规则注释：1Password 插件、IINA 因多语言清理出问题被加入排除。
- **启动时**：Ventura 起“已公证 App 若不再有效签名，首次启动会被 Gatekeeper 阻止”；App Management 阻止其他团队的进程修改已公证 App（WWDC22 10096）；Apple 芯片上 arm64 代码必须有有效签名，页面不匹配会被 SIGKILL（“CODESIGNING Invalid Page”）。
- **重签名不是解药**：公证票据不再匹配；指定要求（DR）改变导致已有隐私授权失效（TN3127）；带受限 entitlement（iCloud、App Group、钥匙串组、推送）的 App 没有匹配的描述文件会在启动时被杀。
- **更新器会还原**：Sparkle 2.3+ 增加 `sparkle:deltaFromSparkleExecutableSize` 与 `deltaFromSparkleLocales`，专门检测“用户剥离了本地化或架构切片”，差分更新失败后回退全量下载，剥离的文件随之回来（https://sparkle-project.github.io/documentation/delta-updates/）。CleanMyMac 文档也承认“App 更新后被删掉的架构会回来”。
- **收益很小**：Eclectic Light 测试 Lipo 在一个 17.2MB 的 App 上只省约 200KB（约 1%）；macOS 27 起此前设为“使用 Rosetta 打开”的 App 会改为原生启动、升级后 Rosetta 不会自动恢复（发布说明 168097174、163213094）。MacPaw 2026 年的文章对通用二进制的表述是：“You can spot them, not split them — that breaks the code signature.”
- **结论**：默认不提供；如果一定要做，只对用户自有、非 App Store、非 Apple、非运行中、Developer ID 签名的 App，在 APFS 克隆副本上操作，用 `SecStaticCodeCheckValidity`（严格、全架构、含嵌套代码）+ Gatekeeper 评估 + Team ID 不变 验证后再替换；保留 `Base.lproj`、开发语言与用户首选语言，同时保留 arm64 与 arm64e；永不重签名（Mole `slim` 的流程）。

### 9.2 删除运行中 App / 浏览器的缓存、SQLite

- SQLite：热日志被“移动、删除或重命名”可能导致数据库损坏；WAL 是数据库持久状态的一部分，数据库与 WAL 分离会丢失已提交事务（https://www.sqlite.org/howtocorrupt.html 、https://www.sqlite.org/wal.html）。
- URLCache：`~/Library/Caches/<id>/Cache.db`（+ `-wal`、`-shm`、`fsCachedData`）；Apple DTS：“不要动 Cache.db……在 NSURLSession 底下删文件曾导致崩溃”（https://developer.apple.com/forums/thread/74020）。
- 删除仍被打开的文件不会立即释放空间（unlink 语义），App 随后又重建缓存，“已释放”数字被夸大；Apple 自己的清除机制也从不删运行中 App 的缓存（WWDC17 204）。
- Firefox：`~/Library/Caches/Firefox/Profiles/*/cache2` 是“可安全删除的缓存”，但 Firefox 运行时删除会让它在重启前不再缓存（bug 1047940，WONTFIX）。Chrome：HTTP 与代码缓存在 `~/Library/Caches/Google/Chrome/<Profile>/{Cache,Code Cache}`，profile 目录中 Cookies/History/Login Data 与 GPUCache/Service Worker 混放。Safari 缓存在 `~/Library/Containers/com.apple.Safari/Data/Library/Caches/com.apple.Safari/WebKitCache`，需 FDA，macOS 27 的 XProtect 可能进一步限制。
- Mole 的事故：#158（`sudo` 清理后 `~/.cache`、`~/.zsh_sessions` 以 root 身份重建，zsh 卡死，需安全模式 + chown 修复）、#1689（删掉 `DiagnosticReports` 目录本身，沙盒化的 `osanalyticshelper` 无法重建，崩溃报告丢失）、#1594（删掉 Homebrew 正在下载的 `.incomplete`、`.lock`）、#1390（Autodesk Fusion 后台进程写已删除的 SQLite 缓存直到磁盘写满）。

### 9.3 iCloud / CloudKit / Photos / Mail / Messages

- `~/Library/Mobile Documents/com~apple~CloudDocs` 就是 iCloud 云盘本身（可能包含桌面与文稿）；Sonoma 起基于 FileProvider，“优化 Mac 储存空间”会把文件驱逐为 dataless 占位；旧的 `.name.icloud` 存根已不存在，基于它的跳过逻辑已失效（Eclectic Light）。
- `~/Library/Caches/CloudKit/com.apple.bird/<hash>/MMCS/ClonedFiles` 曾有 101GB 的个例，作者等 `brctl status` 空闲后才处理，且临时文件会回来；`~/Library/Application Support/CloudDocs` 存同步状态库，删除会强制全量重同步，TidBITS 见过未上传的文件在开关 iCloud 云盘后变成 0KB。
- **Dataless 文件（TN3150）**：任何读数据都会触发重新下载（materialization），甚至列目录（`getattrlistbulk`）或 `fileExists(atPath:)` 都可能触发、导致挂起或 ETIMEDOUT；用 `st_flags` 的 `SF_DATALESS`（0x40000000）识别；扫描线程用 `setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)` 关闭物化并处理 EDEADLK；**删除 dataless 文件几乎不释放本地空间，却会从所有设备的 iCloud 中删除**（iCloud.com“最近删除”保留 30 天）。Dropbox、OneDrive、Google Drive 同样基于 FileProvider。生成 QuickLook 缩略图也会触发下载——重复文件/相似照片扫描必须跳过 dataless 文件。
- Photos：Apple 明确“不要在 Finder 中访问或修改图库内容”；只有系统图库同步到 iCloud 照片，其他图库的原件只在本机；开启 iCloud 照片时在一台设备删除即全部删除。
- Mail：数据在 `~/Library/Mail/V10`（macOS 13–27；macOS 12 为 V9）；Envelope Index 只能在 Mail 退出时重建；删除 V10 会让 IMAP 重新下载，但 **POP 与“我的 Mac 上”的邮件永久丢失**；`Mail Downloads` 是打开附件时的临时副本，受 Mail 设置“移除未编辑的下载”管理；Mail 的“移除附件”会从 IMAP 服务器永久删除附件。
- Messages：`~/Library/Messages/chat.db`（+ `-wal`）与 `Attachments/` 互相引用，手工删附件会留下坏气泡；开启“iCloud 中的信息”时删除会同步到所有设备；官方入口是“系统设置 › 储存空间 › 信息”。

### 9.4 APFS 克隆、稀疏文件、压缩、快照（“删了却没释放”）

- **克隆**：Finder 拷贝/复制、`cp -c`、`clonefile(2)`、`FileManager.copyItem`（APFS 上自动克隆）都会产生克隆，克隆“不占额外空间”；只要伙伴还在，删除其中一个**完全不释放空间**，部分改写过的克隆释放 0~全部之间；“去重工具经常夸大可释放空间”（Eclectic Light 2025-04、2026-11）。常见克隆堆积处：`~/Library/Developer/XCTestDevices`、Chrome 的 `…/X/com.google.Chrome.code_sign_clone`（`du` 180GB，实际释放约 6GB）、每个 git worktree 各一份 `node_modules`（Mole #1728）。
- **工具显示**：`ls` 与 Finder 对每个克隆都显示完整大小；Finder“简介”的“磁盘上”不扣除共享块；`du` 对硬链接去重但不对克隆去重。
- **检测**：`getattrlist(2)` 的 `ATTR_CMNEXT_PRIVATESIZE`（0x8，macOS 10.15+，“不被克隆或快照困住、删除后立即释放的字节数”）、`ATTR_CMNEXT_CLONEID`（0x100）、`ATTR_CMNEXT_EXT_FLAGS`（0x200，`EF_MAY_SHARE_BLOCKS` 0x1、`EF_IS_PURGEABLE` 0x8、`EF_IS_SPARSE` 0x10、`EF_SHARES_ALL_BLOCKS` 0x40）、`ATTR_CMNEXT_CLONE_REFCNT`（0x1000，macOS 14 头文件）；Foundation：`URLResourceKey.mayShareFileContentKey`（“曾被克隆过”而非“现在共享”）、`fileContentIdentifierKey`（只有克隆及其原件会有相同标识）、`isSparseKey`、`isPurgeableKey`。坑：PRIVATESIZE 比 `du -skx` 慢约 2.2 倍；它是逐文件的——两个互为克隆的文件各显示约 0，但两个都删能全部释放，所以要按 CLONEID 分组；必须检查 `ATTR_CMN_RETURNED_ATTRS` 确认属性真的返回，缺失视为“未知”而不是 0。
- **稀疏文件**：APFS 只分配写过的块，数据库、磁盘镜像、VM 磁盘常是稀疏的（一个 VM 名义 107GB、实占 54GB）；`fileSizeKey`/`totalFileSizeKey` 是逻辑大小，`fileAllocatedSizeKey`/`totalFileAllocatedSizeKey` 是分配大小。Docker 文档提醒“其他工具可能按最大文件大小显示 Docker.raw”。
- **透明压缩（decmpfs）**：`UF_COMPRESSED`（0x20）；App Store App 以压缩形式安装（一个 App 表观 231MB、实占 164MB）；反过来只有资源叉的 `Icon\r` 显示 0 字节却占 60KB。
- **快照**：Time Machine 约每小时拍一次本地快照、保留 24 小时，另保留最近一次成功备份的快照“直到需要空间”，macOS 更新前也会拍；“Mac 把快照占用的空间算作可用存储”；快照钉住拍摄时存在的所有块，删除这些文件在快照消失前不释放空间（磁盘工具 › 显示 APFS 快照 的 Private Size 列显示删除它能释放多少）；清除可能失败（26.6.2 上显示 0 可清除而快照占约 94.9GB）；只有 TM 快照可清除，CCC、群晖等第三方快照只能由其 App 删除（Mole #1916：删掉群晖快照后可用空间从 15GB 变 72GB）。`tmutil listlocalsnapshots /`、`tmutil deletelocalsnapshots <日期>`、`tmutil thinlocalsnapshots / [bytes] [urgency]`；`diskutil apfs listSnapshots <vol> -plist`（无需 sudo，含第三方）、`diskutil apfs deleteSnapshot … -wait`。
- 其它“删了不释放”：硬链接（最后一个链接删掉才释放）、仍被打开的已删文件（`lsof +L1`）、废纸篓未清空、dataless 文件、仍挂载的 DMG。

### 9.5 “可清除空间”与“系统数据”、容量 API

- Apple：“系统数据”是“不属于其他类别的文件……你无法管理这一类内容”；磁盘工具的“可用”包含可清除空间，“你无法手动删除被标为可清除的文件，macOS 会在需要时删除”；macOS 自己会清理“可安全删除的缓存和日志，包括临时数据库文件、中断的下载、暂存的 macOS 与 App 更新、Safari 网站数据”。
- “系统数据”其实是“总量减去已命名类别”的余数，常包含：本地快照、`/System/Volumes/VM`（交换文件 + sleepimage）、`/System/Library/AssetsV2`（SIP 保护：Apple Intelligence 模型——Apple 称部分机型“最多 14GB”、Siri 语音、字体、模拟器运行时）、`/Library/Developer/CoreSimulator/Images` 与 `Volumes`、Spotlight 索引、日志、文档版本、Rosetta 缓存 `/var/db/oah`。
- **数字为何对不上**：同一 APFS 容器的卷共享空闲空间，把各卷可用空间相加不可靠；Finder 用自己（常过期）的数字且包含可清除空间；磁盘工具与“重要用途”键用清除系统的最新估算；`df` 不考虑可清除。本机读数（macOS 27.0.1）：`volumeAvailableCapacity` 179.38GB = `df` = `diskutil` 容器空闲；“重要用途”221.34GB；“机会性用途”197.93GB（另有测试显示机会性值小于普通可用值，关系不固定）。
- **CacheDelete**：`deleted` 守护进程驱动 `/System/Library/CacheDelete` 中定义的 28 个服务（Time Machine、cloudd、FileProvider、MobileAsset、Photos、日志、Spotlight、QuickLook 缩略图等），按紧急程度分轮清除，最后才动快照；触发条件是空间不足、复制需要空间、准备系统更新；**没有公开 API 触发清除**，清掉的缓存会回来；剩余 <约 30GB 时可能无法安装系统更新。`purge(8)` 清的是内存中的磁盘缓存，不是磁盘空间（有开源清理工具把它误当“清除可清除空间”）。
- **容量 API**：`volumeAvailableCapacityKey`（实际空闲字节）；`volumeAvailableCapacityForImportantUsageKey`（10.13+，含“预计可通过清除非必要和缓存资源获得的空间”，Apple：不应用来判断能否存放不可替代的数据）；`volumeAvailableCapacityForOpportunisticUsageKey`（10.13+，用于非必要/投机性内容）。坑：“重要用途”只是估算（曾见 100GB 估算对 5.19GB 实际空闲，复制仍被拒绝）；两个清除感知键可能返回 0（=未知，27.2 上有报告）；**值会被缓存**，再次读取前要调用 `removeCachedResourceValue(forKey:)` 或 `removeAllCachedResourceValues()`（Mole 曾因此显示“释放 0”，现在轮询直到空闲空间稳定）。上架 Mac App Store 时这些是“需要说明理由”的 API，需在隐私清单声明 85F4.1（向用户显示空间）与 E174.1（检查空间或空间不足时删除）。
- **清理工具如何虚报“已释放”**：对克隆累加 `du`（“测得” 307GB、实际约 0）；把可清除空间算作可用（Mole #1848：显示 229GB 可用，`df` 只有 177GiB，1.65.0 修复）；快照估算（预测 50.7GB、实际几 GB）；删除本就“可清除”的项只是把字节从可清除挪到可用；稀疏/压缩文件用逻辑大小；废纸篓未清空；文件仍被打开。

### 9.6 完全磁盘访问、TCC、沙盒、SIP

- FDA 覆盖 Mail、Messages、Safari、Time Machine 备份、管理文件；桌面、文稿、下载、iCloud 云盘、第三方云盘、可移除卷与网络卷按文件夹单独弹窗；通过打开面板或拖放获得的访问视为用户意图；FDA 不能越过 Unix 权限/ACL；root 也不能绕过 TCC（返回 EPERM）。TCC 服务键：`SystemPolicyAppBundles`（13+，“更新或删除其他 App”=App 管理）、`SystemPolicyAppData`（14+，“访问其他 App 的数据”）。
- 其他 App 容器：Sonoma（14）访问其他团队的 `~/Library/Containers` 会弹窗，同意只在 App 运行期间有效（WWDC23：已获 FDA 的备份/磁盘管理工具不再额外弹窗）；Sequoia（15）扩展到 `~/Library/Group Containers`（Mole #778：扫描 Group Containers 导致 TCC 弹窗循环，修复方式是先检查可读性、不可读就静默跳过）。
- **macOS 27（已核对 Apple 发布说明）**：“访问其他开发团队的 App 数据容器和 App Group 容器**不再弹窗请求授权；此类访问默认被拒绝**，可由用户在‘隐私与安全性’中管理”（161835690）；“XProtect 现在可能限制访问常被恶意软件盯上的 App 数据……访问其他团队 App 创建的文件可能默认被拒绝”（178668601，据 Eclectic Light 其策略覆盖 Chrome、Brave、Edge、Firefox、Discord 与加密钱包目录）；“App 不再能直接访问本地 TCC 数据库”（90775556）；没有 bundle ID 的进程不能被授予特定容器访问，需改授 FDA（184660124）。https://developer.apple.com/documentation/macos-release-notes/macos-27-release-notes
- **macOS 27.3 RC**：FDA 授权改为鼓励只授予特定文件夹，详见 8.4。https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes
- App 管理（13+）：阻止修改其他团队已公证的 App 包并通知用户，授权需管理员密码与重启 App。卸载失败案例：App Store App 属 root:wheel，移到废纸篓报 EACCES（Mole #1299，错误提示却怪罪 FDA）；Finder AppleScript 回退因缺“自动化”权限报 -1743（Mole #1644，macOS 27.0.1）。
- 沙盒 / App Store：FDA 不解除 App 沙盒；App Store 版只能处理用户选择的文件夹 + 安全书签；审核指南 2.4.5 要求沙盒、禁止提权。CleanMyMac MAS 版缺系统垃圾、语言文件、iOS 备份、TM 快照、Safari 隐私；Lemon MAS 版（Lite）因审核限制没有卸载器，规则也是单独一套（`garbage_appstore_*.xml`）。
- SIP 保护 `/System`、`/usr`（`/usr/local` 除外）、`/bin`、`/sbin`、`/var` 与预装 App；系统卷自 macOS 11 起签名只读。错误码区分：TCC/SIP/沙盒拒绝 → EPERM；Unix 权限 → EACCES；关闭物化时访问 dataless 文件 → EDEADLK。

### 9.7 其它常见坑与用户投诉

- **Apple 的立场**：macOS 自己会清缓存和日志；Apple 告诉开发者“App 不应依赖缓存文件存在”，但很多 App 依赖。Oakley：清缓存“不应被当作例行维护”；清理工具必须有文档、可逆、不搞恐吓式营销；“永远不要动 `/var/db/diagnostics` 中的日志”；Sequoia 已移除 `periodic` 维护脚本。
- **Xcode**：Archives 必须保留（否则无法用崩溃报告诊断）；DerivedData 可重建，但其中的 SourcePackages 删除后会出现 “Missing package product”，需联网重新解析；删除 iOS DeviceSupport 后下次连接设备要重新“Copying shared cache symbols”（watchOS 可达约 1 小时）；模拟器运行时应通过 Xcode 设置 › Components、`xcrun simctl delete unavailable`、`xcrun simctl runtime delete` 删除，后者约 0.3 秒就返回而工作仍在进行，需轮询 `runtime list -j`。
- **Homebrew**：`brew cleanup` 默认删除旧版本与 120 天前的下载（`HOMEBREW_CLEANUP_MAX_AGE_DAYS`），安装/升级后自动运行（除非 `HOMEBREW_NO_INSTALL_CLEANUP`）；会保留已链接、已 pin 与仍被需要的 keg；`--zap` 会删共享的更新器，“其他应用可能受影响”。
- **Docker**：Docker.raw 是稀疏文件，“不要在 Finder 中直接移动”；缩小磁盘大小会删除所有容器与镜像；卸载或“Clean up data”会销毁容器、镜像、卷；安全做法是 `docker system prune`（默认保留卷）。
- **开发依赖缓存**：npkill 提醒“系统中某些已安装的应用需要它们的 node_modules 才能运行”；Maven 本地仓库可能含只在本机的 `mvn install` 产物；Gradle 会自行清理缓存；uv：“直接修改缓存目录永远不安全”；Go 模块缓存是只读的，要用 `go clean -modcache`。
- **Adobe 与 Spotlight**：Adobe 媒体缓存应在 App 内删除或先退出 App；Spotlight 重建索引“可能需要数小时甚至数天”。
- **挂载中的 DMG**：删除后在推出前不释放空间（Fleet 报告每台 Mac 卡住 12–15GB）；Mole #2273 曾把挂载 DMG 中的 App 当成已安装 App。
- **卸载不彻底**：系统扩展——Apple 文档说删除 App 时系统会自动卸载其系统扩展，但 DTS 也说“没有受支持的方式以编程方式卸载系统扩展”，`systemextensionsctl uninstall` 在 SIP 开启时拒绝运行；VPN/网络扩展配置只能由所属 App 删除；kext 需 `kmutil unload` + 删除 + 重启（App 可能会重装）；登录项与后台项：`sfltool dumpbtm` 只能查看，`sfltool resetbtm` 是“核选项”，Ventura 起很多 plist 位于 App 包内。Mole #567 把用户自己写的 LaunchAgent 当孤儿删掉。
- **共享厂商组件**：卸载 Office 会动 `UBF8T346G9.*` 群组容器（Outlook 数据会被删）；Microsoft AutoUpdate 由 Office 与 Teams 共享；Adobe 要求用 Creative Cloud 或 AdobeUninstaller 卸载；Google Keystone 由多个 Google App 共享。
- **名称匹配误伤**：Pearcleaner #587、#571、#506（见 7.2），另有 #203、#617、#99；Mole #1590、#823。
- **名声与安全**：MacKeeper 2015 年因报告虚假问题达成 200 万美元集体诉讼和解、同年约 1300 万账户数据泄露、被杀软标为 PUP；Malwarebytes：这类“系统优化器”会“故意制造误报”；App Store 审核指南 2.3.1(a)、1.1.6、2.4.4 针对误导性宣称；特权 Helper 漏洞：CleanMyMac X CVE-2019-5011、Lemon #148（2026-09 修复）。
- **IM 数据（见 5.5）**：微信隐私政策（2026-08-06 更新）称聊天数据只存储在你的设备和你发送对象的设备上，消息 72 小时内从服务器删除，聊天媒体（图片、音频、视频、文件）120 小时后从服务器自动删除——删除本机副本后聊天中显示“已过期或已被清理”；企业微信、飞书、钉钉可从服务器重新同步历史，但已下载附件、草稿以及超过组织保留期的内容可能只在本地；飞书官方针对登录失败的排障办法是“备份数据后删除 `~/Library/Application Support/LarkShell` 数据文件夹”（等于本地完全重置），钉钉帮助中心也让用户删除 `DingTalkMac` 下所有文件夹——**清理工具绝不能把这些官方“重置”操作当成清理项**；Lemon 用 `mdfind` 定位微信目录，Spotlight 关闭时会失效；微信 4.x 存储位置可在设置中迁移（CleanMyWechat 还会探测 `~/Documents/xwechat_files`）。

---

## 10. 本机实测观察（2026-12-10，macOS 27.0.1，一台开发者工作机）

> 只读统计目录大小与结构，用来校验路径、判断优先级；用户标识已脱敏。

**飞书 / Lark（bundle id `com.electron.lark`，Chromium 内核“LarkShell”）——单个 App 占用约 51 GB，是本机最大的可回收项：**

| 路径 | 大小 | 性质 | 清理建议 |
|---|---|---|---|
| `~/Library/Application Support/LarkShell/iron/users/<uid>/profile_main/Service Worker/CacheStorage` | 14.1 GB | 内嵌 Chromium 的 Service Worker Cache Storage（云文档等 Web 应用离线缓存） | 退出飞书后可删，重开会重新下载；建议“可选、默认不勾选或二次确认” |
| `~/Library/Application Support/LarkShell/aha/users/<uid>/profile_main/WebStorage/<n>/CacheStorage` | 合计 ≈9.8 GB | 同上（新版按分区存储） | 同上 |
| `~/Library/Application Support/LarkShell/aha/users/<uid>/profile_explorer/Service Worker/CacheStorage` | 8.4 GB | 同上 | 同上 |
| `~/Library/Application Support/LarkShell/sdk_storage/log/`（其中 `xlog` 2.5 GB，另有 `native-pc-sdk`、`netlog`、`monitor` 等） | 3.9 GB | 客户端日志 | 退出后可删，默认勾选候选 |
| `~/Library/Application Support/LarkShell/sdk_storage/<uid>/resources/{stickers,images,avatars,medias,files,audios,reaction,temp,...}` | 2.4 GB（表情 2.1 GB） | 聊天资源缓存（消息在服务端，可重新拉取） | 可选；`files` 可能含用户已下载的文件，建议只默认勾选 `stickers/avatars/temp/images` 且按时间筛 |
| `~/Library/Application Support/LarkShell/{CodeCache,GPUCache,GrShaderCache,GraphiteDawnCache,ShaderCache}` 及各 profile 下 `GPUCache` | 0.1 GB 级 | Chromium 编译/着色器缓存 | 退出后可删 |
| `~/Library/Caches/LarkShell/{aha,iron}` | 4.4 GB | HTTP 缓存 | 退出后可删，默认勾选候选 |
| `~/Library/Application Support/LarkShell/*/users/<uid>/*/IndexedDB`、`Local Storage`、`persistent_storage*.db`、`sdk_storage/<uid>/` 下的数据库 | — | 登录态、本地数据库 | **禁止删除** |

**微信 4.2.1（`com.tencent.xinWeChat`，沙盒）——容器 11 GB：**

| 路径（前缀 `~/Library/Containers/com.tencent.xinWeChat/Data/`） | 大小 | 性质 | 清理建议 |
|---|---|---|---|
| `Documents/xwechat_files/<wxid>/msg/attach/<会话hash>/<YYYY-MM>/` | 4.4 GB | 聊天图片等附件 | **用户数据**：微信本地可能是唯一副本，只能“用户明确选择 + 按时间/会话筛选”，或做“搬家” |
| `Documents/xwechat_files/<wxid>/msg/video/<YYYY-MM>/` | 1.3 GB | 聊天视频 | 同上 |
| `Documents/xwechat_files/<wxid>/msg/file/<YYYY-MM>/` | 0.7 GB | 接收的文件（原文件名） | 同上 |
| `Documents/xwechat_files/<wxid>/cache/<YYYY-MM>/` | 0.7 GB | 缓存 | 退出微信后可删，默认勾选候选 |
| `Documents/xwechat_files/<wxid>/temp/{head_image,ImageTemp,Ann}` | 小 | 临时文件/头像缓存 | 可删 |
| `Documents/xwechat_files/<wxid>/business/{emoticon,sns,favorite,xweb,...}` | 0.08 GB | 表情/朋友圈/收藏缓存 | `sns` 可删；`favorite`、`emoticon` 谨慎 |
| `Documents/app_data/radium/{web,users,cache}` | 2.8 GB | 内置 Web/小程序运行时与数据 | 可选，二次确认 |
| `Documents/app_data/log/`、`Documents/app_data/crashinfo/` | 0.44 GB | 日志/崩溃 | 可删 |
| `Documents/xwechat_files/<wxid>/db_storage/`、`Documents/xwechat_files/all_users/`、`Documents/xwechat_files/Backup/<wxid>/` | — | 消息数据库、登录配置、**聊天记录迁移备份** | **禁止删除** |
| `~/Library/Caches/com.tencent.xinWeChat/org.sparkle-project.Sparkle/{Installation,Launcher}`（沙盒外） | 1.9 GB | Sparkle 自动更新残留 | 微信未在更新时可删，默认勾选候选（Lemon 反而整体排除了 `~/Library/Caches/com.tencent.xinWeChat/`） |

**其它 IM：**
- Telegram（`ru.keepcoder.Telegram`）：`~/Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram/stable/account-<id>/postbox/media`（媒体缓存）、`stable/accounts-metadata/media/{cache,short-cache,cache-storage}`、`stable/logs`、`stable/temp`；`postbox/db` 为数据库，禁止删除。（本机共 1.2 GB；Telegram 自带“存储使用”清理设置。）
- Discord（Electron，`com.hnc.Discord`）：`~/Library/Application Support/discord/{Cache,Code Cache,GPUCache}`、旧版本目录 `app-<version>`（当前版本除外）、`download`；`Local Storage`/`IndexedDB` 是登录态，禁止删除。

**用户缓存 Top（`~/Library/Caches`）**：`LarkShell` 4.6 GB、`Google`（Chrome HTTP 缓存）2.5 GB、`ms-playwright`（Playwright 浏览器二进制）2.4 GB、`com.tencent.xinWeChat`（Sparkle 更新残留）1.9 GB、`com.todesktop.<id>.ShipIt`（Squirrel/ShipIt 更新目录 `update.*`）1.9 GB、`Trae CN` 1.2 GB、`cargo-xwin` 1.1 GB、`Homebrew` 0.8 GB、`@<app>-updater`（electron-updater 的 `pending/`）0.7 GB、`CocoaPods` 0.5 GB、`electron`（Electron 下载缓存）0.35 GB。
→ **“自动更新器残留”（Sparkle `org.sparkle-project.Sparkle/`、ShipIt `*.ShipIt/update.*`、electron-updater `*-updater/pending`）是被普遍忽视的 GB 级目标**，三家开源工具都没有专门成类。

**开发者目录**：`~/.android/avd` 18.5 GB、`~/Library/Containers/com.docker.docker` 15.5 GB、`~/.rustup` 8.0 GB、`~/.npm` 4.6 GB、`~/Library/Developer/CoreSimulator/Devices` 4.0 GB、`~/.gradle` 3.3 GB、`~/miniforge3/pkgs` 3.2 GB、`~/.cursor`（扩展）3.0 GB、`~/.cache/uv` 2.9 GB、`~/.cache/huggingface` 1.2 GB、`~/go`（模块缓存）0.8 GB、`~/Library/pnpm` 0.6 GB。
→ 开发者用户的大头是**模拟器/虚拟机镜像与工具链**（AVD、Docker、rustup、CoreSimulator），这些都不是“缓存”，必须做成“列出 + 说明 + 用户勾选”，不能默认删除。

---

## 11. 对本项目的建议

### 11.1 规则分级与默认策略

- **A 默认勾选**：只放“可再生纯缓存/日志/临时文件”，且必须满足：属主 App 及 helper 未运行（未知=运行）、SQLite 族与下载文件未被打开、不在保护名单、删“内容”不删目录。第 5 章标 A 的条目即 MVP 默认集。
- **B 列出不勾选**：可再生但代价高（DerivedData 以外的 Xcode 项、Gradle、模型、Service Worker、模拟器设备）、可能含用户数据（IM 媒体、邮件附件、iOS 备份、下载、安装包、大文件、重复、相似照片、孤儿残留、项目构建产物）。
- **C 只展示 + 引导**：工具链与运行时（rustup 工具链、nvm、conda 发行版、AVD、system-images、Docker.raw、OrbStack、本地模型、Playwright 浏览器）、快照、可清除空间、“系统数据”、iCloud/云盘、Spotify/Telegram 等有内置存储管理的 App。
- **X 永不删除**：第 6 章全部。
- 永远不默认提供：语言文件删除、通用二进制瘦身、强制清除 purgeable、删除快照（只做高级选项且需二次确认）。

### 11.2 按实际收益排的 MVP 优先级（结合第 10 章实测）

1. 用户缓存（按 App 分组）+ 日志 + 浏览器缓存（全部 Chromium 系 profile + Safari + Firefox）+ 通用 Chromium/Electron 缓存清扫。
2. **国内 IM 安全子集**：飞书/Lark（`~/Library/Caches/LarkShell`、日志、Service Worker/WebStorage 的 CacheStorage、更新残留）、微信（日志、WMPF、radium web 缓存、Sparkle 残留、`cache/<月份>`）、企业微信（cefcache、日志）、钉钉（日志）、QQ（缓存、日志）——这是相对 CleanMyMac 等的差异化点；聊天媒体做 B + “迁移到外置盘”。
3. **自动更新器残留**（Sparkle、ShipIt、electron-updater、Edge/Google 更新器、Lark update）——实测 GB 级、竞品几乎都没做。
4. 开发者：Xcode（DerivedData、DeviceSupport 保留最新、`simctl delete unavailable`、CoreSimulator 缓存）、包管理器（优先调用自带命令：`npm cache clean --force`、`pnpm store prune`、`pip cache purge`、`uv cache prune`、`go clean -cache/-modcache`、`brew cleanup --prune=30`、`docker builder prune`/`docker image prune`）。
5. 磁盘可视化 + 大文件（暂存区 + 确认）。
6. App 卸载 + 残留（Mole 式高置信预选）+ 拖入废纸篓监视。
7. 项目构建产物（证据 + Git + 7 天规则）。
8. 重复文件（克隆感知）、相似照片（PhotoKit/Vision）。
9. 安装包（挂载检测）、IPSW、iOS 备份、邮件附件、废纸篓。

### 11.3 规则 DSL（建议综合 Lemon 的 XML 语义与 Mole 的守卫）

每条规则建议包含以下字段（自定义格式，非任何项目源码）：
- `id`、`category`、`title`、`tips`、`tier`（A/B/C/X）、`appBundleIDs`（关联 App，用于“未安装则隐藏”与运行检测）、`appVersion`（可选正则，Lemon 用它区分 Opera 新旧路径）；
- `paths`：基路径（支持 `~`、`$DARWIN_USER_CACHE_DIR`、`$DARWIN_USER_TEMP_DIR`、`<id>`、`*`、`**`、环境变量覆盖如 `$CARGO_HOME`）+ `mode`（self / children / files）+ `maxDepth` + `namePattern`；
- `filters`：`minAgeDays`（按 mtime 或“目录内最新文件 mtime”）、`minSize`、`keepNewest`（N，按 mtime 或版本号；用于 DeviceSupport、旧版本目录）、`requireMarker`（如 `package.json`、`pyvenv.cfg`、`CACHEDIR.TAG`）、`excludeNames`、`excludePaths`；
- `guards`：`processNames`/`bundleIDs`（运行中则跳过）、`sqliteFamily`、`openFileCheck`、`chromiumSingletonLock`、`noSymlink`、`gitTracked`、`sameVolume`；
- `ownerCommand`：优先执行的工具命令（参数、超时、dry-run 形式、成功后是否还需删目录）；
- `protect`：本规则额外保护的子路径；全局保护规则优先于所有清理规则，并支持“保护父目录 + 显式放行子路径”。
- 规则文件应签名并随 App 打包（Lemon 最新版已放弃未签名的服务端知识库）；若做在线更新，必须验签。

### 11.4 扫描与计量实现要点（SwiftUI/AppKit）

- 遍历：`FileManager.enumerator(at:includingPropertiesForKeys:options:)` 或 `getattrlistbulk(2)`；预取 `totalFileAllocatedSizeKey`、`isPackageKey`、`isSymbolicLinkKey`、`isDirectoryKey`、`contentModificationDateKey`、`volumeIdentifierKey`（不跨卷）、`linkCount`（硬链接去重用 inode）；不遍历 `/System/Volumes/Data` 的固件链接重复路径；扫描线程设置 `IOPOL_MATERIALIZE_DATALESS_FILES_OFF` 并跳过 `SF_DATALESS`。
- 大小：显示**分配大小**；对 `EF_MAY_SHARE_BLOCKS` 的文件取 `ATTR_CMNEXT_PRIVATESIZE` 并按 `ATTR_CMNEXT_CLONEID` 分组；共享块时显示“≥ X / 可能小于显示值”。
- 运行检测：`NSWorkspace.runningApplications` + `proc_listallpids`/`proc_pidpath`（覆盖无 bundle 的 helper 与 CLI）；打开文件检测用 libproc（`proc_pidinfo` + `PROC_PIDLISTFDS` + `proc_pidfdinfo`）或受限时间的 `lsof`，拿不到 root 进程视为未知。
- 删除：缓存用 `FileManager.removeItem`（或特权 helper 的窄接口）；用户数据用 `FileManager.trashItem` / `NSWorkspace.recycle` 以保留“放回原处”；删除前重新 `lstat` 比对 dev/inode。
- 空间：显示 `volumeAvailableCapacityKey`（可用）与 `max(0, important − available)`（可清除，macOS 估算）两个值；读取前 `removeAllCachedResourceValues()`；“已释放”= 清理前后可用空间差（轮询至稳定），并解释差额（快照、废纸篓、克隆、仍打开的文件）。
- 其它：快照用 `diskutil apfs listSnapshots / -plist` 与 `tmutil listlocalsnapshots /`；DMG 挂载状态用 `hdiutil info -plist`；模拟器用 `xcrun simctl … -j`；照片用 PhotoKit（删除进“最近删除”）；相似图片用 Vision `VNGenerateImageFeaturePrintRequest`；最后打开时间用 Spotlight `kMDItemLastUsedDate`（Spotlight 关闭时降级并标注）。

### 11.5 权限、分发与合规

- 主版本走 Developer ID 公证直销（全功能 + `SMAppService` 特权 helper，窄接口 + 调用方签名校验）；可选再出一个沙盒 App Store “Lite”（仅用户选择的文件夹、无卸载器），Lemon 与 CleanMyMac 都是这种双版本策略。
- 权限按能力逐项检测与引导；适配 macOS 27 的“其他团队容器默认拒绝”与 27.3 的“按文件夹授予 FDA”；卸载功能需引导“App 管理”权限；App Store App 为 root:wheel 需特殊处理。
- 使用稳定的签名身份（否则 TCC 授权随更新失效，TN3127）；上架需在隐私清单声明磁盘空间 API 理由 85F4.1、E174.1。
- **许可证**：Lemon（GPLv3，LemonDaemon 为 GPLv2）、Mole（GPLv3）、DevCleaner（GPLv3）为强 copyleft，Pearcleaner 为 Apache-2.0 + Commons Clause（禁止售卖），npkill/kondo 为 MIT。闭源或付费 App 不要复制其代码或原样复制规则文件；路径作为事实可以参考，但应自行整理、用自己的格式表达并自行验证。
- 不做恐吓式营销：不显示“发现 N 个问题”，数字如实、可追溯（每条结果都能“在 Finder 中显示”并说明为何可删）。

### 11.6 必备回归测试（来自各项目的真实事故）

- 预览与执行不一致（Mole #2039）；删除目录本身导致系统无法重建（#1689）；特权进程在用户目录创建 root 文件（#158）；删除下载中的 `.incomplete`（#1594）；删除被占用 SQLite 导致写满磁盘（#1390）；把用户自建 LaunchAgent / 运行中代理当孤儿（#567、#1590）；删除 AI 工具记忆（#823）；容量 API 缓存导致“释放 0”（#1848）；TCC 弹窗循环（#778）。
- 卸载误伤：同名文档目录（Pearcleaner #587）、同名无关文件夹（#571）、共享的 Firefox 配置被 Nightly 卸载删除（#506）、Apple 受保护容器进废纸篓无法清空（#616）；bundle id 过短（Lemon：FinalShell 的 bundle id `st` 匹配了所有 plist）。
- 瘦身/语言：签名验证、arm64e 保留、Sparkle 差分更新（Lemon #40、Pearcleaner #575、Android Studio 更新失败）。
- 数据：iCloud dataless 文件不被物化、不被删除；APFS 克隆的重复文件不宣称可释放；挂载 DMG；POP 邮件附件。

---

## 附录 A：主要来源

正文各处已内联链接，以下为主要来源汇总。

- 开源源码（本文分析基线）：Lemon https://github.com/Tencent/lemon-cleaner/tree/2ed3d0444719c974ed9599dc78de095322cb60a8 ；Pearcleaner https://github.com/alienator88/Pearcleaner/tree/7724df7111bff82ae243301cf701992ef05ecf19 ；Mole https://github.com/tw93/Mole/tree/729d13c1974088a28cc8b4f170944911b687df1a 与 https://github.com/tw93/Mole/blob/main/SECURITY_AUDIT.md ；DevCleaner https://github.com/vashpan/xcode-dev-cleaner ；npkill https://github.com/voidcosmos/npkill ；kondo https://github.com/tbillington/kondo ；CleanMyMac CLI https://github.com/MacPaw/cleanmymac-cli
- 开源项目 issue：Lemon #40、#46、#148（https://github.com/Tencent/lemon-cleaner/issues）；Pearcleaner #506、#571、#575、#587、#616（https://github.com/alienator88/Pearcleaner/issues）；Mole #158、#269、#567、#778、#823、#999、#1299、#1390、#1590、#1594、#1644、#1689、#1728、#1848、#1916、#2039、#2273（https://github.com/tw93/Mole/issues）
- 厂商文档：CleanMyMac 知识库 https://macpaw.com/support/cleanmymac/knowledgebase/ （system-junk、system-junk-cleanup-list、safety-database、space-lens-results、duplicate-files、similar-images、cloud-cleanup、maintenance-tasks、cleanmymac-agent、full-disk-access、ignore-lists、ai-clutter）；Gemini 2 智能选择 https://macpaw.com/support/gemini/knowledgebase/gemini-2-smart-selection ；BuhoCleaner 指南 https://www.drbuho.com/buhocleaner/guide/ ；DaisyDisk 指南 https://daisydiskapp.com/guide/4/en/ ；GrandPerspective https://grandperspectiv.sourceforge.net/ ；AppCleaner https://freemacsoft.net/appcleaner/releasenotes.html ；Nektony https://nektony.com/help/app-cleaner ；OnyX https://www.titanium-software.fr/en/onyx_release.html ；Cleaner One Pro https://helpcenter.trendlife.com/en-us/article/tmka-09127/ ；腾讯柠檬 https://lemon.qq.com/
- Apple：TN2206 代码签名 https://developer.apple.com/library/archive/technotes/tn2206/_index.html ；TN3127 https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements ；TN3150 dataless 文件 https://developer.apple.com/documentation/technotes/tn3150-getting-ready-for-data-less-files ；容量 API https://developer.apple.com/documentation/foundation/checking-volume-storage-capacity ；macOS 27 发布说明 https://developer.apple.com/documentation/macos-release-notes/macos-27-release-notes ；macOS 27.3 发布说明 https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes ；Time Machine 本地快照 https://support.apple.com/en-us/102154 ；系统数据 https://support.apple.com/guide/mac-help/mchl3d437fbc/mac ；优化储存空间 https://support.apple.com/guide/mac-help/optimize-storage-space-sysp4ee93ca4/mac ；WWDC22 10096、WWDC23 10053；隐私清单 API 理由 https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype
- 技术文章：Eclectic Light（Howard Oakley）关于系统数据、可清除空间、快照、APFS 克隆、稀疏文件、iCloud/FileProvider、日志、TCC 的系列文章 https://eclecticlight.co/ ；SQLite https://www.sqlite.org/howtocorrupt.html 、https://www.sqlite.org/wal.html ；Sparkle 差分更新 https://sparkle-project.github.io/documentation/delta-updates/ ；Monolingual FAQ https://ingmarstein.github.io/Monolingual/faq.html ；TidBITS 2026-12-08 关于 macOS 27.3 权限 https://tidbits.com/2026/12/08/macos-27-3-makes-powerful-app-permissions-scarier-and-more-confusing/ ；微信隐私政策 https://www.wechat.com/en/privacy_policy.html ；飞书帮助中心 https://www.feishu.cn/hc/zh-CN/articles/360049067738 ；Homebrew Cask（wechat/feishu/lark/dingtalk 的 zap 列表）https://github.com/Homebrew/homebrew-cask
