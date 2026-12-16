<p align="center">
  <img src="docs/assets/icon.png" width="128" alt="大肥鱼管家图标">
</p>

<h1 align="center">大肥鱼管家</h1>

<p align="center">
  <b>你的 Mac 管家</b> —— 磁盘清理、系统监控、开发环境、AI 用量和日常效率工具，一个原生 App 全管了。<br>清理默认保守，可解释、可恢复。<br>
  <a href="https://anrans.github.io/dafeiyu-butler/"><b>官网</b></a> ·
  <a href="https://anrans.github.io/dafeiyu-butler/guide.html"><b>使用指南</b></a> ·
  <a href="README.en.md">English</a>
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111?logo=apple">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-SwiftUI%20%2B%20AppKit-F05138?logo=swift&logoColor=white">
  <img alt="Apple Silicon / Intel" src="https://img.shields.io/badge/arch-Apple%20Silicon%20%7C%20Intel-555">
  <img alt="License MIT" src="https://img.shields.io/badge/license-MIT-6366F1">
</p>

<p align="center">
  <img src="docs/assets/clean-dark.png" width="860" alt="智能清理（深色）">
</p>

大肥鱼管家用 SwiftUI + AppKit 写成，没有第三方依赖，支持 Apple 芯片和 Intel（macOS 14+）。
清理方面**只做磁盘清理**：不做杀毒、内存加速、隐私清理、启动项管理。扫描全部是只读的，删除前一定会让你确认。
另有启动器、剪贴板历史、鼠标增强（平滑滚动、侧键与拖动手势）、显示器亮度调节和壁纸等日常效率工具。
面向开发者，还能管理本机的开发环境（语言版本总览、PATH 体检、安装与切换版本）、项目、编辑器扩展与各种包、端口与后台服务，并通过 MCP 让 Claude Code 等 AI 工具读取这些信息。
界面是通透的玻璃，背景默认是一片慢慢转动的星空，主窗口右下方画着一个星座（黄道十二星座、猎户座、北斗七星，可以固定一个、跟着日期或自动轮换，在侧边栏顶上的调色板或设置 › 通用 › 外观里选；也可以换回跟着形象主题的深海 / 奶节背景）。

> 2.0 起由 **Pomelo 柚子清理** 更名为 **大肥鱼管家**（英文名 Dafeiyu），图标是“爱干饭的鲸鱼女仆”大肥鱼。从旧版本升级时，设置、系统授权和数据（清理记录、剪贴板历史、脚本命令）都会自动沿用，旧的 `pomelo://` 链接也还能用。

> 2.1 新增 **AI 用量**（Codex、Claude Code 等订阅的 5 小时 / 每周额度还剩多少、什么时候重置，以及每天的 token 消耗）和 **桌面小组件**（AI 余量、今日 Token、电脑状态）；配色换成大肥鱼的海蓝色系；菜单栏的磁盘可以显示剩余百分比。

> 2.2 新增 **测速**（磁盘顺序 / 4K 随机读写，网速、网络响应能力和延迟）、**系统通知**（AI 额度快用完、用完、用得太快、已重置，磁盘空间不足）、**检查更新**和**定时自动清理**（默认关闭，只清安全的缓存和日志）；AI 用量可以**按 API 价格折算费用**、**按项目统计**，第一次读取先显示最近的记录；菜单栏可以显示 **AI 余量**；新增 **开发** 桌面小组件（正在监听的端口、没提交的项目）；浅色模式的主按钮更清楚；内存占用大幅下降：菜单栏的小字改在 CPU 上画，不再一直占着约 270 MB 显存，主窗口关掉 1 分钟后也会释放界面（后台常驻约 70 MB，之前在 170～440 MB 之间来回跳）。

> 界面支持**简体中文和 English**：默认跟随系统语言，可在“设置 › 通用 › 语言”里随时切换，命令行工具和 MCP 服务器也跟着这个设置。从 1.x 升级的用户默认保持中文。

## 截图

| 系统监控（深色） | 浅色模式 |
|---|---|
| <img src="docs/assets/monitor-dark.png" alt="系统监控 深色"> | <img src="docs/assets/monitor-light.png" alt="系统监控 浅色"> |
| <img src="docs/assets/clean-light.png" alt="智能清理 浅色"> | 菜单栏实时监控：<br><br><img src="docs/assets/menubar.png" width="320" alt="菜单栏监控"> |

桌面小组件（示例数据）：

| 深色 | 浅色 |
|---|---|
| <img src="docs/assets/widgets-dark.png" alt="桌面小组件 深色"> | <img src="docs/assets/widgets-light.png" alt="桌面小组件 浅色"> |

> 截图用的是默认的海蓝主题色，可在侧边栏的调色盘按钮里切换。

## 功能

每个模块的详细用法、默认勾选规则和常见问题见 **[使用指南](https://anrans.github.io/dafeiyu-butler/guide.html)**。


| 模块 | 做什么 |
|---|---|
| **智能清理** | 一键扫描可清理文件，按类别展示：应用缓存、浏览器缓存、聊天与办公软件（飞书 / 微信 / QQ / 企业微信 / 钉钉 / Telegram）、开发工具（Xcode、模拟器运行时、真机安装缓存、npm / pnpm / pip / uv / Gradle / Go / Cargo / CocoaPods / Homebrew / Docker / Android 模拟器……）、日志与崩溃报告、临时文件、安装包与固件、废纸篓、邮件附件、iOS 备份、Time Machine 本地快照。自动识别 Chromium / Electron 应用（Chrome、飞书、Notion、Cursor、VS Code 等）的缓存与离线网页缓存，以及自动更新器残留（ShipIt / Sparkle / 旧版 CLI）。 |
| **空间透镜** | 并行扫描整个主目录或整块磁盘，用两层方块图 + 排序列表展示，逐层点进去，找到真正占空间的东西；支持快速查看、在访达中显示、删除。外置硬盘、U 盘、SD 卡和网络共享也能分析：首页的“其他磁盘”列出每个盘的剩余容量，点“分析”即可（APFS、HFS+、ExFAT、FAT、NTFS 只读、SMB 都行）；侧边栏和菜单栏面板也显示它们还剩多少。 |
| **大文件** | 找出 ≥ 50 MB～5 GB 的文件，按类型 / 位置（我的文件 / 应用数据）/ 上次使用时间筛选；空格键快速查看。照片图库不可在此删除。 |
| **重复文件** | 大小 → 头尾哈希 → 完整 SHA-256 三级比对；识别 APFS 克隆（删了也不释放空间）；跳过 git 仓库、依赖与构建目录、程序库；只对照片 / 视频 / 文档 / 安装包等自动勾选，每组至少保留一份。 |
| **相似照片** | 用系统 Vision 特征向量在本机分析，找出连拍、重复保存、轻微裁剪的照片，每组保留分辨率最高的一张。 |
| **应用卸载** | 列出应用大小与上次使用时间；按 bundle id / 名称 / Team ID 找出全部相关文件（容器、缓存、偏好设置、启动项、崩溃报告……），并标注匹配可信度；支持“仅清除数据（重置应用）”；另有“已删除应用的残留”扫描。 |
| **系统监控** | 类似柠檬的菜单栏监控：菜单栏实时显示网速 / CPU / GPU / 内存 / 温度 / 磁盘可用空间或剩余百分比 / AI 余量 / AI 输出速度（可选），点开是监控面板（磁盘与一键清理、CPU 与 GPU 使用率、性能核 / 能效核、内存构成与压力、温度与风扇转速、网络、占用最高的进程、电池）。主窗口还有完整的“系统监控”页：历史曲线、每个核心的负载、GPU 渲染器 / Tiler、显存、进程表（可排序搜索）。关闭主窗口后大肥鱼管家留在菜单栏，可设置登录时启动。菜单栏数字左边是形象主题的小头像；右键点菜单栏图标可以把数字收起、只留头像，再右键一次展开。 |
| **项目清理** | 找出代码目录里的 `node_modules`、`target`、`build`、`.gradle`、`.venv`、`Pods`、`.next`、`DerivedData` 等（必须有对应的 `package.json` / `Cargo.toml` 等标志文件），按 git 仓库归组，默认只勾选 30 天没动过的项目。 |
| **任务** | 个人任务看板：待办 / 进行中 / 卡住 / 已完成四列，拖动卡片改状态和顺序；截止日期（可带具体时间）、提醒、优先级、标签、所属项目、清单和进展记录都在一张卡片上，逾期的标红、快到期的标黄；到点发系统通知，通知上直接点“完成”或“1 小时后提醒”，可选每日摘要。Claude Code、Cursor、Codex 等 AI 工具可以通过 MCP 列任务、告诉你现在该做什么、新建任务、边做边记进展，改动马上出现在看板上（标着“AI”）；命令行 `dafeiyu tasks` 也能用。详见下方 [任务看板](#任务看板)。 |
| **启动器** | 全局快捷键 ⌥空格 呼出：搜索应用（支持拼音和首字母）、系统设置的面板、文件、系统命令（含音量、媒体播放、退出所有应用）和大肥鱼管家的各个模块，网址直接打开、快捷链接和网页搜索，另有剪贴板历史；会记住你用什么输入找到了什么；开发者用的项目、小工具（时间戳、JSON、Base64、颜色、端口……）和自己写的脚本命令也在这里。详见下方 [启动器](#启动器)。 |
| **鼠标增强** | 让普通鼠标像触控板一样好用：平滑滚动（可带惯性、模拟触控板）、按住 ⇧ / ⌥ / ⌃ / ⌘ 横向 / 精确 / 快速滚动和缩放、侧键前进后退、按住侧键拖动切换桌面，自定义中键和侧键的单击 / 双击 / 长按 / 拖动 / 滚动。可一键导入 Mac Mouse Fix 的设置。详见下方 [鼠标增强](#鼠标增强)。 |
| **开发环境** | 各语言（Node、Python、Rust、Go、Java、.NET、Ruby、Deno、Bun、Swift / Xcode、Android SDK）当前用的版本、装了哪些、从哪来、占多大；PATH 体检（重复、失效、Homebrew 被系统命令挡住、pip 和 python 不配套、JDK 没注册……）并一键修复；安装 / 切换 / 卸载版本（Node、Go 官方包，Python 用 uv，Rust 用 rustup），默认版本写进托管的 env.sh。详见下方 [开发环境](#开发环境)。 |
| **项目** | 在项目目录里找出所有 git 仓库：分支、改动、未推送的提交、技术栈，以及 `.nvmrc`、`.python-version`、`go.mod` 等声明的版本本机有没有；用 VS Code / Cursor / Xcode 等打开、在终端打开、运行 Claude Code、`git fetch` / `pull`。启动器里输入项目名直接打开。详见下方 [项目、开发小工具与脚本命令](#项目开发小工具与脚本命令)。 |
| **扩展与包** | VS Code、Cursor 等编辑器的扩展（两边对比、一键装到另一个编辑器、清理升级后留下的旧版本）；Homebrew（可升级的、自己装的 / 依赖、被谁依赖、升级、卸载、cleanup）；npm / pnpm / bun / uv / pipx / cargo / go / dotnet 全局包；各 AI 工具（Claude Code、Claude Desktop、Cursor、VS Code、Windsurf、Gemini、Codex）配置的 MCP 服务器，可复制到其他工具。 |
| **服务与端口** | 正在监听的端口：哪个进程、完整命令行、在哪个项目目录里跑的、对应哪个容器，一键打开 / 结束；Docker 与 colima、按 compose 项目分组的容器；Homebrew 服务；用户的后台任务（LaunchAgents）。 |
| **AI 工具接入（MCP）** | `dafeiyu mcp` 是一个 MCP 服务器：Claude Code、Cursor、Codex、Gemini CLI 等 AI 工具可以直接查询这台 Mac 的开发环境与体检、项目、端口、服务与容器、扩展与包、磁盘和系统状态（10 个只读工具，密钥打码），还能用你的任务看板列任务、记进展（7 个工具，只改大肥鱼管家自己的任务看板）。设置 › 开发 里一键接入。详见下方 [AI 工具接入（MCP）](#ai-工具接入mcp)。 |
| **AI 用量** | Codex、Claude Code 等订阅的 5 小时 / 每周额度还剩多少、什么时候重置，用得偏快还是偏慢、照现在的速度什么时候用完；Claude Code、Codex、Antigravity（Gemini）今天 / 7 天 / 30 天用了多少 token，按模型和输入 / 输出 / 缓存拆开，按 API 价格折算成美元，按项目统计。额度快用完、用完时发通知。只读本机文件，不读登录凭据。详见下方 [AI 用量](#ai-用量)。 |
| **桌面小组件** | 四个 WidgetKit 小组件（小、中两种尺寸）：AI 余量、今日 Token、电脑状态、开发（端口和没提交的项目）。详见下方 [桌面小组件](#桌面小组件)。 |
| **测速** | 磁盘：在所选磁盘上写一个临时文件，测顺序读写和 4K 随机读写（绕过系统缓存，写入计时包含真正落盘，测完立刻删除）；网络：用 macOS 自带的 `networkQuality` 测下载、上传、响应能力（RPM）和空闲延迟，默认连就近的测速节点。保留最近 20 次结果。详见下方 [测速](#测速)。 |
| **显示器** | 读取和调节每台显示器的亮度、对比度：外接显示器走 DDC/CI 直接调硬件亮度，内建屏和苹果显示器用系统亮度，都不支持时软件调暗；键盘亮度键可以调外接显示器，菜单栏面板、启动器（“亮度 60”）、快捷键、鼠标按键都能调。详见下方 [显示器亮度](#显示器亮度)。 |
| **壁纸** | 只要 4K、分横屏 / 竖屏：Danbooru 上全年龄的二次元插画（默认）、必应历年的每日一图、维基共享资源的精选图片，以及按两套形象主题配色在本机画的主题壁纸，都能按分类筛；点缩略图放大预览（可以缩放、左右翻、全屏看），鼠标移到缩略图上一键设为桌面，多台显示器分主屏 / 副屏、竖着放的显示器铺竖屏壁纸；每小时 / 每天自动换，可以只在收藏里轮换；刘海屏可以把刘海藏进黑边；保存到“图片”文件夹。详见下方 [壁纸](#壁纸)。 |

## 安全设计

清理软件最怕删错。大肥鱼管家的原则是“默认保守、可解释、可恢复”：

- **分级勾选**：只有能自动重新生成的缓存和日志默认勾选（`可安全清理`）；重新下载代价大的（模拟器运行时、Gradle 依赖、AI 模型、JetBrains 索引……）标为 `谨慎`，默认不勾选；聊天图片视频文件、安装包、设备备份、Xcode 归档等标为 `个人数据`，默认不勾选，并且**默认移到废纸篓**。
- **永不触碰**：iCloud 云盘、CloudKit、钥匙串、照片图库、邮件和聊天记录数据库（如飞书 `messages.db`、微信 `db_storage`）、Cookies / Local Storage / IndexedDB 等站点数据、Yarn Berry 全局缓存、`npx` / `pnpm dlx` 缓存；安全 / 终端管控 / VPN / 输入法 / 密码管理 / 网盘同步类软件（如飞连、CorpLink、WeType、Defender、OneDrive）的任何数据；Office 共享容器。
- **路径认领**：具体规则（如“Chrome 缓存”）先认领路径，通用规则（如 `~/Library/Caches/*`）自动排除已认领的子目录 —— 同一份数据只会出现一次，取消勾选一项不会被另一项“顺带”删掉。
- **删除引擎**（`Remover`）：删除前再过一遍 `PathSafety`（受保护目录、系统目录、云盘目录、`..`、经过符号链接的路径一律拒绝；“清空内容”和“删除目录本身”分开判断）；遍历时**不跟随符号链接、不跨越挂载点**、不删除套接字等特殊文件；按时间过滤时保留最近修改的文件和目录。
- **管理员权限**：系统级目录只在你确认后，通过系统密码框一次性授权；只重试真正失败的路径，绝不越过被排除的子路径；用 `find -xdev -delete`（不跨设备、不清除“已锁定”标记）而不是 root 身份的 `rm -rf`；移到废纸篓用 `mv -n`，重名也绝不覆盖。
- **废纸篓**：只删除扫描时已经在废纸篓里的项目，并且最先执行 —— 同一次清理中“移到废纸篓”的个人数据不会被顺手清空。
- **卸载**：应用本体和所有残留（包括系统目录中的）都移到废纸篓，可以恢复；同一 bundle id 装了两份（如 Xcode 与 Xcode-beta）时，共用的数据不会默认勾选；安全 / 管控类软件不允许在这里卸载。
- **运行中的应用**：清理浏览器、飞书等的缓存前提示退出（可自动退出）。
- **不修改 App 本体**：不删除语言文件、不瘦身二进制（会破坏代码签名）。
- **重复文件 / 相似照片**：跳过 git 仓库与依赖目录，只对照片、视频、文档、安装包等自动勾选，每组强制至少保留一份；相似照片的每一张都必须与保留的那张直接相似。
- **独立审查**：删除相关代码经过一轮独立的只读安全审查，发现的问题均已修复并补了回归测试（`swift test`，26 个用例，删除只发生在临时目录）。

## 监控的数据来源与开销

全部是系统公开接口，只读：CPU 来自 mach `host_processor_info`，内存来自 `host_statistics64`（口径与“活动监视器”一致），网络来自 `sysctl NET_RT_IFLIST2`（只统计物理网卡，不重复计算 VPN 隧道），磁盘读写来自 IOKit `IOBlockStorageDriver`，GPU 来自 IOKit `IOAccelerator` 的性能统计，温度与风扇来自 AppleSMC（只读），进程来自 libproc（只能看到当前用户的进程）。

每次采样约 1–2 ms；进程列表只在面板或监控页打开时才采样；“可清除空间”计算较慢，30 秒刷新一次；温度 4 秒读一次。

## 视觉效果

界面版式取自 [UI Moments · 界面图鉴](https://github.com/guanmo-ai/ui-moments)（MIT）：近黑页面，卡片采用“舞台 + 标题条”结构；在原作单色的基础上提高了对比度，并加了一套颜色——配色取自大肥鱼形象的海蓝色系（深色外观是深海，浅色外观是海雾白，App 和桌面小组件共用 `Sources/DafeiyuWidgetUI/Palette.swift`），海蓝强调色用于按钮、开关和进度，CPU、GPU、内存、磁盘、网络、温度、电池各有固定颜色，另有安全、注意、危险三种状态色。正文用 Geist、数字用 Geist Mono，缓动曲线为 `cubic-bezier(.16,1,.3,1)`。原作的几个控件已用 SwiftUI 重写，不嵌网页、不加依赖：

- 呼吸球：首页“扫描”按钮，以及没有进度时的等待状态
- 潮汐进度：有进度的扫描 / 清理
- 长按确认：清理确认框里要按住约 1 秒才会开始清理
- 墨滴开关：所有开关
- 叶片分段：刷新间隔、进程排序、卸载页切换
- 下载环：进度环和完成时的对勾

**液态玻璃**：窗口底透出模糊后的桌面，并铺几团柔和的彩色光晕；侧边栏、卡片、底部操作栏、菜单栏面板都是玻璃面板，主按钮和扫描球是彩色玻璃。macOS 26 及以上使用系统的 Liquid Glass（`glassEffect`），更早的系统退回到毛玻璃材质。

**主题切换**：侧边栏顶部的月亮 / 太阳按钮一键切换深色和浅色，调色盘按钮可选外观（跟随系统 / 深色 / 浅色）和主题色（海蓝、深海、海雾、珊瑚、沙滩、海藻）。设置页的“外观”分区里也能改。

开启系统“减弱动态效果”后，持续动画会自动关闭。来源与许可见 [CREDITS.md](CREDITS.md)。

## 常驻后台与开机自启

- 点窗口的关闭按钮或按 ⌘W 只是隐藏窗口，大肥鱼管家继续在后台运行（菜单栏监控照常工作）；点程序坞图标或菜单栏面板里的“打开主窗口”即可恢复。
- 开着菜单栏监控时，在程序坞里右键“退出”或按 ⌘Q 也只关掉主界面和程序坞图标，菜单栏继续运行；要彻底退出，用菜单栏面板底部的“退出”或 ⌥⌘Q。关机、重启、注销不受影响。
- 首次运行会把大肥鱼管家注册为登录项（`SMAppService`），开机后静默启动、不弹窗口。可在 设置 › 通用 › 启动与后台 里关闭“开机自启”或“关闭窗口后继续在后台运行”。
- 登录项绑定的是 App 所在路径：把 `Dafeiyu.app` 移到“应用程序”文件夹后，请在设置里重新打开一次“开机自启”。

## 下载安装

**一行命令（推荐）**：在“终端”里运行，会下载最新版、校验 SHA-256、安装到“应用程序”并打开：

```bash
curl -fsSL https://anrans.github.io/dafeiyu-butler/install.sh | bash
```

**或者下载 DMG**：从 [Releases](https://github.com/AnranS/dafeiyu-butler/releases/latest) 下载 `Dafeiyu.dmg`，把大肥鱼管家拖进“应用程序”。大肥鱼管家没有付费的 Apple 开发者签名，第一次打开会被系统拦下：到 系统设置 › 隐私与安全性，在页面下方点“仍要打开”即可（只需一次），或在终端执行 `xattr -dr com.apple.quarantine /Applications/Dafeiyu.app`。

> 每个新版本的临时签名都不同，更新后需要在“完全磁盘访问权限”里重新勾选一次大肥鱼管家。更新方法：彻底退出大肥鱼管家（菜单栏面板“退出”或 ⌥⌘Q），再运行一次上面的命令。

发布新版本：`./scripts/make_release.sh` 生成 `build/release/` 下的 `Dafeiyu.dmg`、`Dafeiyu.zip` 和 `SHA256SUMS.txt`，上传到 GitHub Release 即可（文件名固定，`releases/latest/download/…` 始终指向最新版）。

## 构建与安装

构建需要 Xcode 26 及以上（用到了 macOS 26 SDK 的 Liquid Glass 接口）；生成的 App 可在 macOS 14 及以上运行，旧系统自动退回毛玻璃效果。

```bash
git clone https://github.com/AnranS/dafeiyu-butler.git && cd dafeiyu-butler
./scripts/build_app.sh                 # 生成 build/Dafeiyu.app（本机架构）
UNIVERSAL=1 ./scripts/build_app.sh     # Apple 芯片 + Intel 通用二进制
open build/Dafeiyu.app                  # 运行
cp -R build/Dafeiyu.app /Applications/  # 安装
./scripts/install_local.sh             # 构建并替换“应用程序”里的大肥鱼管家（有开发证书时自动用固定签名，重建后不用重新授权）
swift test                             # 单元测试（只在临时目录里创建 / 删除文件）
```

**首次运行请授予“完全磁盘访问权限”**：系统设置 › 隐私与安全性 › 完全磁盘访问权限 → 添加大肥鱼管家，然后重新打开大肥鱼管家。否则微信、邮件、Safari、废纸篓等受保护目录无法扫描（macOS 27 起其他 App 的容器默认拒绝访问）。

> 默认使用临时签名（ad-hoc），每次重新构建签名都会变化，需要在“完全磁盘访问权限”里重新勾选一次。
> 有开发者证书的话可以用固定签名：`SIGN_IDENTITY="Apple Development: 你的名字" ./scripts/build_app.sh`。
>
> 图标由 `swift scripts/make_icon.swift Resources/AppIcon.icns docs/assets` 用大肥鱼形象（`Resources/Icon/dafeiyu.png`）生成，同时输出官网用的 `icon.png`、`icon-256.png` 和 `favicon.png`。
>
> 界面文字：代码里直接写中文（SwiftUI 的 `Text("…")` 自动本地化，其他地方用 `L("…")`），英文在 `Resources/Localization/en.lproj/Localizable.strings`。改了界面文字后运行 `python3 scripts/l10n.py check`，它会列出漏翻的、忘了包 `L()` 的中文和占位符不一致的译文；`missing` / `merge` 子命令用来导出和合并翻译。

## 启动器

在任何地方按 **⌥空格**（可在 设置 › 启动器 里改）呼出搜索框，类似 Spotlight / Raycast：

- **应用**：支持拼音和首字母（`wx`、`weixin` 都能找到微信）、英文缩写（`vsc`），中文系统里也能用英文名搜（`calculator` 找到计算器），旧名字也行（“系统偏好设置”）；应用包里带的应用（Xcode 里的 Instruments 等）也能搜到。可打开、在访达中显示、复制路径、退出、重新打开、用大肥鱼管家卸载。
- **系统设置的面板**：声音、蓝牙、通用、锁屏……直接打开对应的设置页。
- **文件**：用 Spotlight 索引搜索主目录（可在设置里关闭），至少输入 3 个字符或 2 个汉字才搜；可打开、在访达中显示、复制路径、用空间透镜分析、移到废纸篓。
- **大肥鱼管家**：磁盘余量，直接打开某个模块或打开并开始扫描。
- **系统命令**：锁定屏幕、睡眠、关闭显示器、切换深浅色、调高 / 调低音量、静音、麦克风静音、播放 / 暂停、上一首 / 下一首、显示桌面、隐藏其他应用、显示 / 隐藏隐藏文件、清空废纸篓、推出所有磁盘、退出应用、退出所有应用、重新启动、关机、注销。会删除文件或关闭应用的命令都会先确认；“退出所有应用”不会退出大肥鱼管家自己、访达，以及安全软件、VPN、输入法。
- **网址和快捷链接**：输入像网址的内容（`github.com/apple`、`localhost:3000`）时最上面是“在浏览器打开”；输入“关键词 内容”直接搜索（`bd 天气`、`gh swift`、`fy hello`），结果最后是“用百度搜索…”这类网页搜索。预设百度、必应、GitHub、B 站、知乎、翻译（有道），可以在 设置 › 启动器 › 快捷链接 里增删改，网址里的 `{argument}` 会换成输入的内容。打字时不联网，选中后才打开浏览器。
- **剪贴板历史**：记录复制过的文字、图片和文件，可搜索，↩ 粘贴回之前的应用。只保存在本机（`~/Library/Application Support/Dafeiyu/Clipboard`，仅当前用户可读），默认保留 7 天；密码管理器和标记为“机密 / 临时”的内容不会记录。可以单独设一个快捷键，也可以在设置里关闭并清空。

**排序**：启动器会记住你用什么输入找到了什么。规则依次是：快捷链接的关键词完全一致 > 名字完全一致 > 17 天内用同样的输入选过它 > 17 天内选它时的输入以现在的输入开头（上次输入 `termi` 选了终端，这次输入 `te` 终端也排在前面）> 匹配程度（完全一致 / 开头 / 单词开头 / 包含 / 按顺序出现）> 使用频率（每用一次加 100 分，每 10 天减半）> 应用优先。记录只存在本机（`~/Library/Application Support/Dafeiyu/launcher-memory.json`）。

**设置 › 启动器** 里还可以：打开时自动切到英文输入法（ABC 或任选一个英文输入源，关掉后切回原来的）；关掉后 15～90 秒内再打开时保留上次的搜索。

| 按键 | 作用 |
|---|---|
| ↑ ↓（或 ⌃P ⌃N） | 移动 |
| ↩ / ⌘↩ | 默认操作 / 第二个操作 |
| ⌘K | 查看全部操作，打开后直接打字筛选（⌫ 删字，Esc 先清空筛选再关闭） |
| ⌘⇧C | 复制路径 |
| ⌃X | 移到废纸篓 / 删除这条剪贴板记录 |
| ⌃⇧X | 清空剪贴板历史 |
| ⌘W | 关闭 |
| ⌘, | 打开设置 |
| ⌫（输入框为空时） | 返回上一级 |
| Esc | 清空输入 → 返回上一级 → 关闭 |

- 直接粘贴需要在 系统设置 › 隐私与安全性 › 辅助功能 里勾选大肥鱼管家；没勾选时内容会复制到剪贴板，自己按 ⌘V 即可。粘贴时按当前键盘布局找 V 键（Dvorak 等布局也能粘贴）。
- 播放 / 暂停、上一首 / 下一首、显示桌面是模拟按键，同样需要“辅助功能”权限；音量、静音、麦克风直接调系统音频，不需要权限。
- 切换深浅色、重新启动、关机、注销通过“系统事件”执行，第一次使用时系统会询问是否允许。
- 快捷键被其他应用（例如 Raycast、Alfred、输入法）占用时，设置页会提示，换一个即可。

## 鼠标增强

侧边栏 **鼠标增强** 页（默认关闭，右上角打开）。只接管普通鼠标的滚轮和中键 / 侧键，**触控板、妙控鼠标和左右键不受影响**；需要在 系统设置 › 隐私与安全性 › 辅助功能 里勾选大肥鱼管家。

- **平滑滚动**：关 / 低 / 标准 / 高（带惯性）；速度 跟随系统 / 慢 / 中 / 快，滚得越快一格走得越远，连续快速拨动会逐步加速。滚动的总距离始终等于滚了几格，惯性只决定怎么停下；点一下鼠标就停。
- **模拟触控板**：发送和触控板一样带“开始 / 抬起 / 惯性”阶段的事件，页面边缘有回弹。
- **按住修饰键滚动**（可改）：⇧ 横向、⌥ 精确、⌃ 快速（一格接近一屏）、⌘ 缩放（发送双指捏合手势，Safari、预览、地图、Figma 里可平滑缩放）。
- **鼠标按键**：按键 + 单击 / 双击 / 长按 / 按住拖动 / 按住滚动 + 可选修饰键 → 动作。动作包括后退 / 前进（按应用自动选择三指轻扫、侧键或 ⌘[）、调度中心、应用程序窗口、显示桌面、左右切换桌面、启动台、通知中心、聚焦搜索、查询、截屏、智能缩放、中键、媒体键、任意快捷键、大肥鱼管家启动器和剪贴板历史；拖动手势有“切换桌面与调度中心”和“拖动滚动”。点“按一下鼠标按键来添加”可自动识别按键。
- **从 Mac Mouse Fix 迁移**：第一次打开时自动读取 Mac Mouse Fix 的设置（只读），不支持的项会列出。两者同时运行会冲突，Mac Mouse Fix 运行时大肥鱼管家自动暂停，页面上可一键停用它。
- 菜单栏面板顶部和启动器（搜“鼠标增强”）可以快速开关；某些应用（游戏、远程桌面）可以排除。

实现：独立线程上的 `CGEventTap` + 跟显示器刷新同步的 `CADisplayLink` 动画（实测 240 Hz 显示器上每 4.16 ms 一帧）；滚动距离用“匀速 + 摩擦减速”的解析解计算，单元测试覆盖滚动物理、触控板阶段、按键状态机和设置导入。功能设计参考 [Mac Mouse Fix](https://github.com/noah-nuebling/mac-mouse-fix)，代码为独立实现，详见 [CREDITS.md](CREDITS.md)。

## 开发环境

侧边栏 **Develop › 开发环境**（⌥⌘1）。先跑一次你的登录 shell 拿到和终端里一样的 PATH，再检测各语言：

- **总览**：每种语言终端里实际用的版本和路径，所有已装版本（大肥鱼管家 / uv / rustup / Homebrew / 系统 / nvm / pyenv / SDKMAN……）、占用空间，可在访达中显示。
- **体检**：终端启动耗时、PATH 重复和失效的目录、Homebrew 被 /usr/bin 挡住（例如 python3、pip3 用到系统自带的旧版本）、同名命令装了好几份、pip3 和 python3 不配套、JAVA_HOME 与 java 不一致、系统 java_home 找不到 Homebrew 的 JDK、ANDROID_HOME 缺失、命令行工具没装、失效的命令链接、git 身份。能修的有“修复”按钮，执行前会列出要改的内容或要跑的命令。
- **托管的 env.sh**：大肥鱼管家只改开发环境目录（`DEVTOOLS_HOME`，默认 `~/Library/Developer/dev-environment`）里 env.sh 中用标记包起来的那一段，写入前自动备份到 `~/Library/Application Support/Dafeiyu/Backups`；PATH 去重、Homebrew 挪到系统目录前面、默认 Node / Go、JAVA_HOME、ANDROID_HOME 都在这一段里，可以重复 source，zsh 和 bash 都有测试。写入后会重新解析登录环境核对是否真的生效。
- **版本**：Node.js、Go 下载官方发行包（校验 SHA-256）装到开发环境目录；Python 用 uv，Rust 用 rustup，JDK 用 Homebrew。可设为默认、卸载（移到废纸篓或用对应工具卸载）。下载源可选官方或国内镜像（npmmirror、golang.google.cn、rsproxy、uv 的 Python 镜像）。
- **命令行**：`dafeiyu env`、`dafeiyu doctor`（都支持 `--json`）。

## 扩展与包、服务与端口

- **扩展与包**（⌥⌘3）：编辑器扩展按扩展汇总，看每个编辑器装的版本，缺的一键用该编辑器的命令行装上；升级扩展后残留的旧版本目录可移到废纸篓。Homebrew 列出可升级的包、“自己装的 / 作为依赖”、被谁依赖，单个或全部升级、卸载、`brew cleanup`、`brew autoremove`。全局包支持升级和卸载。MCP 服务器按名字汇总各工具里的配置（环境变量和请求头的值不显示），可以复制到其他工具：Claude Code 用它自己的 `claude mcp add-json`，其他工具直接写配置文件并先备份。
- **服务与端口**（⌥⌘4）：每 5 秒刷新监听端口（`lsof`），同一进程的多个端口合在一行，显示完整命令行和工作目录，colima / Docker 转发的端口标出容器名；可打开 `http://localhost:端口`、结束进程。系统进程和安全 / VPN 类软件不提供结束。容器可启停、重启、看日志、删除；colima 可启停；Homebrew 服务和 LaunchAgents 可停用 / 启用 / 重启。
- 所有会改动东西的操作都先确认并显示要执行的命令，执行时在任务控制台里实时输出。
- **命令行**：`dafeiyu extensions`、`dafeiyu ports`、`dafeiyu services`（都支持 `--json`；JSON 里不包含 MCP 的原始配置）。

## 项目、开发小工具与脚本命令

- **项目**（⌥⌘2）：在项目目录（设置 › 开发，和“项目清理”共用，默认是主目录）里找出所有 git 仓库（含工作树），按最近活动 / 最近打开 / 名称排序。每行显示分支、改动数、未推送 / 未拉取的提交（`git status --porcelain=v2`，不加锁、不改动仓库）、技术栈，以及项目声明的版本：`.nvmrc`、`.node-version`、`package.json` 的 engines、`.python-version`、`pyproject.toml` 的 requires-python、`go.mod`、`rust-toolchain.toml`、`global.json`、`.tool-versions` 等，本机没有符合的版本时标红。可以用设定的编辑器打开（Xcode 会打开 .xcworkspace / .xcodeproj / Package.swift）、在终端打开、在终端里运行 Claude Code、打开仓库网页、`git fetch`、`git pull --ff-only`。
- **启动器里的项目**：输入项目名（支持拼音和首字母），↩ 用编辑器打开，⌘↩ 在终端打开，⌘K 里还有 Claude Code、访达、仓库网页。
- **启动器里的开发小工具**：直接输入，↩ 复制结果，⌘K 看其他格式：
  - `now` / `ts`：当前时间戳；10 位或 13 位时间戳 → 本地时间、UTC、ISO 8601；`2026-12-13 10:00` → 时间戳
  - `uuid`；`b64 文本`、`b64d …`、`url …`、`urld …`、`md5 …`、`sha1 …`、`sha256 …`、`hex 255`；带 `%XX` 的文字自动给出 URL 解码
  - `0x1F`、`0b1010`、`0o17`：进制换算；`#6366f1`、`rgb(99 102 241)`：颜色的 HEX / RGB / HSL / SwiftUI / NSColor 写法
  - 粘贴 JSON 自动格式化（⌘↩ 压缩成一行）；输入 `json` 处理剪贴板里的 JSON
  - `:3000`、`port 3000`、`端口 3000`：谁在监听这个端口，可打开网页、在访达中显示它的目录、结束进程
- **脚本命令**：把脚本放进 `~/Library/Application Support/Dafeiyu/Scripts`（设置 › 开发 里可以打开文件夹、新建示例），就会出现在启动器里。在开头的注释里写元数据（每行一个，值写到行尾）：

  ```bash
  #!/bin/zsh
  # @dafeiyu.title 重启本地数据库
  # @dafeiyu.subtitle docker compose restart
  # @dafeiyu.icon arrow.clockwise
  # @dafeiyu.mode silent
  # @dafeiyu.argument 服务名
  # @dafeiyu.confirm 确定要重启吗？
  # @dafeiyu.cwd ~/code/my-app
  docker compose restart "$1"
  ```

  `mode`：`silent` 只在右上角提示第一行输出，`output` 在任务控制台里显示全部输出（默认），`terminal` 在终端里运行。`argument`：需要参数时在启动器里输入“标题 参数”。`confirm`：运行前先确认。`cwd`：工作目录（默认主目录）。另有 `keywords`（额外的搜索词）。脚本在你的登录环境里运行（PATH 和终端里一样）；有 `#!` 的直接执行（自动补上可执行权限），没有的用 `/bin/sh`。
- **命令行**：`dafeiyu repos [目录…]` 列出仓库和状态（支持 `--json`）。

## AI 工具接入（MCP）

`dafeiyu mcp` 在标准输入输出上提供一个 [MCP](https://modelcontextprotocol.io) 服务器，让 AI 编程工具不用猜、也不用跑一堆命令，就能知道这台 Mac 的情况。**除了任务看板的四个写入工具，全部只读**：只查询，不安装、不删除、不结束进程、不改配置；命令行、LaunchAgents 和 MCP 配置里像密钥的部分会打码，其他工具配置里的环境变量和请求头的值从不返回。任务看板的写入工具（`create_task`、`update_task`、`log_progress`、`complete_task`）只改大肥鱼管家自己的任务文件，不能删任务；它们在 `tools/list` 里标着 `readOnlyHint: false`、`destructiveHint: false`，客户端可以据此决定要不要先问你。

| 工具 | 返回什么 |
|---|---|
| `dev_environment` | 各语言（Node、Python、Rust、Go、Java、.NET、Ruby、Deno、Bun、Swift、Android SDK）终端里实际用的版本和路径、装了哪些、从哪来；shell、PATH、DEVTOOLS_HOME |
| `dev_doctor` | 开发环境体检：PATH、Homebrew 被挡住、重复安装、pip 和 python 不配套、JDK、Android、git 身份……带具体的修复命令 |
| `list_projects` | 项目目录里的 git 仓库：分支、技术栈、声明的版本、最近活动，可按名字筛选、带上 git 状态 |
| `project_details` | 某个项目：分支和改动、最近的提交、声明的版本本机有没有、从这个目录启动的端口、node_modules 等构建产物的大小 |
| `listening_ports` | 正在监听的端口：进程、命令行、工作目录、对应的容器 |
| `dev_services` | Homebrew 服务、Docker / colima / OrbStack 容器、LaunchAgents |
| `installed_packages` | 编辑器扩展、Homebrew、全局包、各 AI 工具配置的 MCP 服务器 |
| `disk_overview` | 磁盘余量（启动盘，以及外置硬盘和网络共享），智能清理能清出多少（按类别），可选项目构建产物 |
| `system_status` | CPU、GPU、内存压力、温度、网络和磁盘读写、电池、占用最高的进程 |
| `ai_usage` | AI 订阅还剩多少：每个窗口已用 / 剩余、重置时间、节奏、照现在的速度多久用完；今天 / 7 天 / 30 天的 token 消耗，近 7 天按模型 |
| `list_tasks` | 任务看板上的任务（默认没完成的 + 最近 7 天完成的），可按状态、标签、项目、文字、截止范围（已逾期 / 今天 / 7 天内）筛选 |
| `get_task` | 一个任务的全部：备注、清单（带 id）、进展记录（谁记的：app / mcp / cli）、截止、提醒 |
| `task_agenda` | 现在该做什么：逾期的、今天到期的、进行中的、接下来的待办（高优先级在前），卡住的单列；带现在的本地时间和一句建议 |
| `create_task` | 新建任务（标题、备注、状态、优先级、截止、提醒、标签、项目、清单）；已经有同名的没完成的任务时返回那个，不重复建 |
| `update_task` | 改任务的任意字段，清单可以加项、勾选、取消、删除；传 null 清掉截止、提醒、项目 |
| `log_progress` | 记一笔进展（AI 边做边记），可以顺便勾掉清单项、填进度百分比、改成卡住；待办的会变成进行中 |
| `complete_task` | 完成任务，可以附一句收尾的话 |

**接入**：设置 › 开发 › AI 工具接入，检测到的工具旁边点“接入”——Claude Code 用它自己的 `claude mcp add-json --scope user` 命令；Cursor、VS Code、Windsurf、Claude Desktop、Gemini CLI 写它们的 MCP 配置文件，Codex 写 `~/.codex/config.toml`，写之前都先备份。“测试”会真的启动一次服务器握手并列出工具。手动配置：

```json
{
  "mcpServers": {
    "dafeiyu": {
      "command": "/Applications/Dafeiyu.app/Contents/Helpers/dafeiyu",
      "args": ["mcp"]
    }
  }
}
```

```bash
claude mcp add-json --scope user dafeiyu '{"command":"/Applications/Dafeiyu.app/Contents/Helpers/dafeiyu","args":["mcp"]}'
```

协议版本：支持 2026-07-28（无状态，`server/discover`）以及 2025-11-25、2025-06-18、2025-03-26、2024-11-05（`initialize` 握手）。日志只写 stderr，工具调用在后台并行执行。

## 任务看板

侧边栏 **任务** 页（⌥⌘8，`dafeiyu://tasks`）是一块个人看板，给自己记事，也给 AI 工具用：

- **看板**：待办 / 进行中 / 卡住 / 已完成四列，拖动卡片换列、排先后，右键可以移到别的列、编辑、删除（先确认）。卡片上是标题、优先级（三格信号，高红 / 中黄 / 低灰）、截止（逾期红、今天和明天黄）、提醒、标签、所属项目、清单进度条和最近一笔进展；最近一次是 AI 工具改的，右上角标着“AI”。已完成那一列默认只显示 7 天内完成的。
- **顶上**：已逾期、今天到期、进行中、本周完成几项（点前两个只看这些）；筛选“全部 / 今天 / 已逾期 / 本周（7 天内到期）/ 各个标签”；⌘F 搜标题、备注、标签、清单和进展，⌘N 新建。
- **编辑**：点卡片打开编辑框：标题、状态、优先级、截止（日期，可以带具体时间）、提醒（有常用时间可选）、标签、所属项目（名字或本机仓库路径）、备注、清单（勾选、改字、上移下移、删除；没有清单时可以手动拖进度）、进展记录（时间、谁记的、状态变化）。保存时只写在框里改过的地方：编辑期间 AI 工具记的进展、改的别的字段都还在。
- **提醒**：到了任务上设的提醒时间——没设提醒、截止带着具体时间的，到截止时间——发系统通知，通知上可以直接点“完成”或“1 小时后提醒”，点通知本身打开这个任务。另有“每日任务摘要”（默认关闭）：每天在设好的时间说一声今天到期几项、逾期几项。都在设置 › 通用 › 通知里。提醒交给系统按时发（`UNCalendarNotificationTrigger`），不靠 App 自己的定时器；看板每次变了（包括 AI 工具、命令行改的）就重新对一遍排着的通知，任务完成或删掉后它的通知也撤掉。
- **AI 工具**：接入 MCP（设置 › 开发 › AI 工具接入）后，Claude Code、Cursor、Codex 等可以问“我现在该做什么”（`task_agenda`）、帮你建任务和拆清单（`create_task`）、做事时一步一步记进展（`log_progress`）、做完了标记完成（`complete_task`）。它们只能改任务看板，不能删任务；进展记录里写着是谁记的。
- **命令行**：`dafeiyu tasks`（现在该做什么）、`tasks list`、`tasks show <id>`、`tasks add "标题" --due 明天 --priority high --tag 工作`、`tasks note <id> "做到哪了" --check 1`、`tasks move <id> blocked`、`tasks done <id>`，都支持 `--json`。时间可以写 `2026-12-20`、`2026-12-20T15:00`、带时区的 ISO 8601、`今天` / `明天 15:00` / `后天`、`+2h`、`3 天后`。
- **存储**：`~/Library/Application Support/Dafeiyu/Tasks/tasks.json`（可读的 JSON）。App、命令行、MCP 服务器是不同的进程：每次改都先加文件锁、重新读最新的文件再改、整个文件原子替换，同时改也不会互相覆盖；App 盯着这个文件夹（系统的文件事件，不轮询），别处一改看板马上跟着变。认不出来的字段和任务（更新的版本写的）原样保留；文件整个解不开时另存一份 `tasks.json.corrupt-…`、从空的开始，并在页面上说一声。试用 MCP、写脚本时可以用环境变量 `DAFEIYU_TASKS_FILE` 换一个文件，不碰自己真的任务。

## AI 用量

侧边栏 **AI 用量** 页（⌥⌘5，`dafeiyu://ai`）分两块：

- **订阅余量**：每个账号的 5 小时 / 每周额度还剩多少、什么时候重置；按时间均匀消耗来比，标出“用得偏快 / 偏慢 / 节奏正常”，照现在的速度会在重置前用完时提醒。算法参考本机 Persona 的做法：
  - **Codex**：会话记录（`~/.codex/sessions`）里自带额度，用过一次就有。
  - **Claude Code**：额度只交给“状态栏命令”。把 `~/.claude/settings.json` 的 `statusLine` 设成 `dafeiyu statusline`（页面里可以一键复制），它只把额度存到 `~/Library/Application Support/Dafeiyu/AIUsage/claude.json`，再显示一行“模型 · 目录 · 5h 23% · 7d 41%”；已经有状态栏命令的，写成 `dafeiyu statusline -- 原来的命令`。用 API Key 或第三方网关登录时没有订阅额度。大肥鱼管家不会自己改 settings.json。
  - **Persona**：装了 Persona 时，也读它汇总的 `~/.persona/usage/windows.json`。
  - 同一账号按“窗口长度 + 重置时间”合并（Codex 同时开着几个会话时，同一窗口的重置时间会差十几分钟，所以 Codex 放宽到 20 分钟以内）；超过 3 天的样本、已过重置时间的窗口不显示；账号名是邮箱时只显示服务名。
- **Token 消耗**：Claude Code（`~/.claude/projects`）、Codex（`~/.codex/sessions`）和 Antigravity CLI（`~/.gemini/antigravity-cli`，Google 的编程助手，跑的是 Gemini）今天 / 近 7 天 / 近 30 天用了多少 token，按工具、模型、输入 / 输出 / 缓存写入 / 缓存读取拆开，并画出每小时 / 每天的柱状图。流式输出的重复行、续聊复制过来的旧消息只算一次。Antigravity 的记录是每次模型调用一行，只取这一行开头的用量数字（模型、输入、命中缓存、输出、时间），压缩上下文的那次调用也算；会话目录挪到别的盘再链回来的照样读，盘拔掉以后已经记下的数字还在。没用过 Antigravity 的电脑上不会多出这一栏。第一次要把几 GB 的记录读一遍（十几秒），会先读最近 36 小时的记录、先显示今天的数字，再在后台读完其余的；之后只读新增的部分。统计结果存在 `~/Library/Application Support/Dafeiyu/AIUsage`（只有数字，没有对话内容）。
- **按 API 价格折算**：按各模型公开的 API 价格（美元 / 100 万 token，输入、输出、缓存写入、缓存读取分开算）折算成美元，只是参考，订阅用户实际不按这个付费。内置价格表在 `Sources/PomeloCore/AI/AIPricing.swift`（更新于 2026-12-14），可以用 `~/Library/Application Support/Dafeiyu/AIUsage/prices.json` 覆盖或补充：`{"模型 id": {"input": 3, "output": 15, "cacheWrite": 3.75, "cacheRead": 0.3}}`。没有价格的模型单独列出，不计入总数。内置的只有 Anthropic、OpenAI 的价格：Antigravity 里的 Gemini 模型不折算，想算就在 prices.json 里补上（模型名后面的推理档位 `-low` / `-medium` / `-high` / `-xhigh` 不用写）；它里面用的 Claude 模型按 Anthropic 的价格算。
- **按项目**：每个会话按开始时的工作目录归到项目（Antigravity 的从它的会话索引里查，只读工作目录这一列），列出近 7 天每个项目用了多少 token、折算多少钱，右键可以在访达中显示。
- **通知**：额度用到 80%、用完、照现在的速度会在重置前用完、已经重置时各提醒一次（设置 › 通用 › 通知里可以关）。

不读、也不发送任何登录凭据（不读 `~/.codex/auth.json`、钥匙串，不调用额度接口）。菜单栏面板里有“AI 余量”卡片，菜单栏上也可以显示 AI 余量和 **AI 输出速度（TPS）**——本机 Claude Code、Codex、Antigravity 最近 2 分钟每秒输出多少 token，同时跑几个会话时是加起来的速度（按会话记录估算：从上一条消息或工具结果算到回复写完，包含等第一个 token 的时间；只在勾选这一项时才盯着记录文件）；启动器输入“额度”“用量”直接看；命令行 `dafeiyu ai`（加 `--json`）；MCP 工具 `ai_usage`（含折算费用，不含项目路径）。

## 桌面小组件

在桌面或通知中心点右键 › “编辑小组件…”，搜索“大肥鱼”。四个小组件都有小、中两种尺寸，点一下打开对应的页面：

- **AI 余量**：最紧张的额度还剩多少、什么时候重置（中号列出前三个）
- **今日 Token**：今天 Claude Code、Codex、Antigravity 各用了多少，近 7 天的柱状图
- **电脑状态**：磁盘可用空间、内存、CPU，智能清理上次扫描能清出多少
- **开发**：正在监听的端口（是哪个项目在跑）、有没提交改动的项目。只在桌面上放了这个小组件时才去查，最多 10 分钟一次；项目来自“项目”页扫描过的仓库（按最近活动取前 40 个）

小组件在系统沙盒里运行，只能读大肥鱼管家写的快照 `~/Library/Application Support/Dafeiyu/Widgets/snapshot.json`（不含邮箱等账号信息），磁盘和内存自己实时读。大肥鱼管家运行时每 10 分钟更新一次快照，语言跟随 App 的设置。临时签名（ad-hoc）的构建，系统可能不加载小组件；`install_local.sh` 会自动使用钥匙串里的 Apple Development 证书签名。

## 测速

侧边栏 **测速** 页（⌥⌘6，`dafeiyu://speedtest`，加 `?run=disk`、`net` 或 `all` 直接开始）：

- **磁盘**：选一块磁盘和测试文件大小（256 MB / 1 GB / 4 GB），在上面写一个临时文件（启动盘写在系统的临时文件夹里），测顺序写入、顺序读取（8 MB 块，取几轮里最好的一轮）和 4K 随机写入、读取（队列深度 1，各 3 秒）。读写都绕过系统缓存（`F_NOCACHE`），写入的计时包含真正落盘（`F_FULLFSYNC`）；测完立刻删除，上次没删掉的也会先清掉。剩余空间不够“文件大小 + 2 GB（或总容量的 5%）”时不测。测试期间这块磁盘会很忙。
- **网络**：用 macOS 自带的 `networkQuality` 和苹果的测速服务，最长 20 秒，会用掉几百 MB 到几 GB 流量（按流量计费的网络慎用）。“测速节点”默认是**就近节点**：下载、延迟和响应能力连测速域名按 DNS 就近解析到的 CDN 节点（国内一般就在本省或邻省）；这些节点不收大的上传，上传仍交给苹果分配的节点。选**苹果分配**就照苹果下发的配置，所有连接都去它指定的那一个节点（在国内常常分到东京，空闲延迟要高一个数量级）。就近节点没测成时自动改用苹果分配的节点，结果上会注明。命令行 `dafeiyu speedtest net --server apple` 用苹果分配的节点。响应能力是网络忙的时候每分钟能完成多少次往返（RPM），越高越不卡：1000 以上为高，300 到 1000 为中，300 以下为低。
- 最近 20 次结果存在 `~/Library/Application Support/Dafeiyu/SpeedTest/history.json`。启动器里输入“测网速”“测磁盘速度”；命令行 `dafeiyu speedtest`。

## 通知、检查更新与定时自动清理

- **通知**：AI 额度（见上方）；磁盘剩余空间少于 20 GB 或 10% 时提醒，一天最多一次，点通知打开智能清理并开始扫描；任务提醒和每日任务摘要（见 [任务看板](#任务看板)）。设置 › 通用 › 通知里可以分别关掉。
- **检查更新**：打开后 1 分钟、之后每 6 小时看一次 GitHub 上最新发布的版本，有新版本时在菜单栏面板顶部提示，点一下打开下载页（不会自动下载安装）。设置 › 关于里可以关掉或手动检查。
- **定时自动清理**（默认关闭，设置 › 清理里打开）：每天或每周在后台扫描一次，只清默认勾选的安全项目（应用缓存、日志、临时文件、开发工具缓存）。不清废纸篓、个人数据、安装包、邮件附件和设备备份，不跑清理命令，不要管理员密码；相关应用开着时跳过它的缓存；省电模式下不清。每次都记进清理记录，释放超过 50 MB 时发通知。

## 显示器亮度

侧边栏 **显示器** 页（⌘0）列出每台显示器的分辨率、刷新率和调节方式，可以拖动亮度和对比度：

- **外接显示器**：通过 DDC/CI 直接调显示器的硬件亮度（和按显示器上的按钮一样，不损失画质）。Apple 芯片上经 IOAVService 收发 I2C，按 IORegistry 路径把每台显示器和它的控制通道一一对应，两台同型号的显示器也不会调错。读不到时请在显示器菜单里打开 DDC/CI；HDR 模式下有些显示器会锁定亮度。
- **内建屏、苹果显示器**：系统亮度（和亮度键同一条路）。
- **都不支持时**（扩展坞、DisplayLink、Intel Mac 的外接屏）：软件调暗，只能调暗，退出大肥鱼管家后自动恢复。
- **键盘亮度键**：按 F1 / F2 时调鼠标所在的外接显示器（也可以设成所有显示器），按住 ⌥⇧ 微调；内建屏和苹果显示器仍交给系统。需要“辅助功能”权限。另可设置调亮 / 调暗快捷键，调节时右上角显示亮度。
- **其他入口**：菜单栏面板的“亮度”卡片；启动器输入“亮度 60”“亮度 +10”；鼠标按键的“调高 / 调低亮度”；`dafeiyu://brightness?set=60`、`?step=-10`（可加 `&display=all` 或显示器名字）；命令行 `dafeiyu display`、`dafeiyu brightness 60 [显示器]`。

## 壁纸

侧边栏 **壁纸** 页（⌥⌘7，`dafeiyu://wallpaper`，加 `?next=1` 直接换一张）。功能设计参考了 macOS 壁纸应用 Pap.er，代码为独立实现：

- **只要 4K**：横屏至少 3840×2160，竖屏至少 2160×3840，比例也要像屏幕（全景长条、接近正方形的不要）。可以切 **横屏 / 竖屏**，默认跟着要设的显示器；竖屏图设到横屏显示器上会提示裁切，可以先存到“图片”给手机用。
- **二次元**（默认）：[Danbooru](https://danbooru.donmai.us) 上全年龄（rating:g）的插画，另外滤掉漫画、设定图、文字为主、梗图、黑白图、草稿和不适合放在桌面上的图，同一张图的几个版本只留一张。分类：热门（最近两个月最受欢迎的）、全部、风光、星空、城市、冰雪、花木、少女、原创；也可以按角色或作品搜，中文、日文名会先查成 Danbooru 的标签（比如“初音未来” → `hatsune_miku`）。版权归各画师，只供个人当壁纸用，每张都能点出处看原帖。
- **必应**：必应每日一图。最近两周从必应拿，更早的按 GitHub 上 [niumoo/bing-wallpaper](https://github.com/niumoo/bing-wallpaper) 每天记下的列表从必应下载 UHD 原图（2021 年 2 月以来约 2100 张，只有横屏，只用必应标明可以做壁纸的图）；按标题里的词分成风光、山峰、水景、冰雪、星空、花木、动物、城市、建筑（难免有分错的），也可以搜标题。
- **维基精选**：维基共享资源的精选图片（Featured pictures），按分类每次随机挑一批：每日一图、全部、风光、山峰、水景、冰雪、星空、花木、动物、城市、建筑、室内，横竖都有；卡片上写着作者和许可证。
- **主题壁纸**：深海 / 海雾 / 奶节夜 / 奶油，按屏幕分辨率在本机画（至少 4K，横竖都有），点“换一组气泡的位置”重新排。
- **设为桌面**：鼠标移到缩略图上点“设为壁纸”，旁边的按钮直接存到“图片”；有多台显示器时，“设到”下拉写着主屏 / 副屏和横竖，点“识别”会在每块屏幕上显示它是哪块；设到所有显示器时横屏的图设到横着的屏幕、竖屏的图设到竖着的屏幕，“现在的壁纸”按屏幕的真实排布显示每块的壁纸。系统只给当前这个桌面（空间）换壁纸，切到别的桌面时，那里如果还是这里设过的壁纸，会同步成最新的一张，你在别处单独设的不会被改。
- **放大预览**：点缩略图（或悬停时的放大按钮、右键菜单）在整个窗口里看大图：先显示缩略图，原图下好了再换上，下好的原图设为壁纸时直接用，不再下一遍。双指捏合、双击或点放大镜放大到原图像素，放大后拖动或两指滑动看细节；← → 切换（翻到最后一张会接着加载下一批），↩ 设为壁纸，Esc 或空格关闭，点图外面的空白也关闭。“全屏看”按设成桌面时的样子铺满整块屏幕，按任意键退出。“现在的壁纸”是这里设过的，点它的预览图也能放大看。
- **自动换**：每小时或每天从选定的来源换一张（默认二次元；二次元、必应、维基按页面上选的分类挑，横竖跟着要设的显示器，屏幕有横有竖时两边各换一张；每天换必应、分类是“全部”时就用当天那张）；省电模式下不从网上换。可以勾选“换形象主题或深浅外观时跟着换主题壁纸”。
- **刘海屏**：可以在图片顶部画一条和菜单栏一样高的黑边，刘海就看不出来了。
- **收藏与最近**：爱心收藏；“最近”列出设过的壁纸；可以保存到 `~/Pictures/Dafeiyu`、在访达中显示、打开出处页。
- 设过的壁纸存在 `~/Library/Application Support/Dafeiyu/Wallpapers`（不在收藏里的最多留 24 张），缩略图缓存在 `~/Library/Caches/Dafeiyu/Wallpapers`，放大预览时下载的原图缓存在 `~/Library/Caches/Dafeiyu/WallpaperPreviews`（最多留 8 张）。只在打开这一页或开了自动换时联网，请求里不带任何个人信息。图片版权见 [CREDITS.md](CREDITS.md)。启动器里输入“换一张壁纸”。

## `dafeiyu://` 链接

其他工具（快捷指令、Alfred、Raycast、脚本）可以用链接打开大肥鱼管家的某个页面或启动器。链接只会打开页面或开始扫描，**从不删除任何东西**。

有三个链接会改东西：调亮度（`brightness?set=` / `?step=`）、开始测速（`speedtest?run=`）、换壁纸（`wallpaper?next=1`）。它们从别的程序发来时会先问你：不允许 / 允许 / 始终允许这个来源；选过“始终允许”的来源在设置 › 通用 › 链接里可以收回。终端和脚本里的 `open` 发完就退出、认不出是谁，统一算“命令行和脚本”；写脚本更适合直接用命令行 `dafeiyu brightness 60`、`dafeiyu speedtest`，不经过链接。

```bash
open "dafeiyu://junk?scan=1"                                # 打开智能清理并开始扫描
open "dafeiyu://uninstaller?app=com.example.SomeApp"       # 在卸载页选中某个应用
open "dafeiyu://monitor"                                    # 系统监控
open "dafeiyu://clipboard"                                  # 剪贴板历史
```

页面名：`junk` `spacelens` `large-files` `duplicates` `similar` `uninstaller` `projects` `monitor` `settings` `mouse` `display` `env` `repos` `extensions` `services` `ai` `speedtest` `wallpaper` `tasks`（`tasks?id=<任务 id>` 打开这个任务），以及 `launcher`（启动器）和 `clipboard`（剪贴板历史）；`scan=1` 对智能清理、空间透镜、大文件、项目清理有效，`dafeiyu://settings?tab=dev` 打开设置的某个分页（`general` `cleaning` `launcher` `dev` `about`）。

## 命令行

`dafeiyu` 用同一套引擎扫描，随 App 一起安装在 `Dafeiyu.app/Contents/Helpers/dafeiyu`。除了 `trash` 以外只输出结果，**不删除任何东西**（`speedtest` 会写一个临时文件，测完删除；`tasks` 只改大肥鱼管家自己的任务看板）：

```bash
alias dafeiyu=/Applications/Dafeiyu.app/Contents/Helpers/dafeiyu
dafeiyu junk -v        # 智能清理预览（-v 列出每个位置）
dafeiyu tree ~         # 主目录里最大的子项
dafeiyu large ~ 500    # ≥500 MB 的文件
dafeiyu projects ~     # 项目构建产物
dafeiyu leftovers com.example.SomeApp
dafeiyu disk           # 磁盘容量：启动盘、外置硬盘、网络共享（要分析某个盘：dafeiyu tree /Volumes/<名字>）
dafeiyu trash <路径>…  # 移到废纸篓（可恢复；系统和受保护目录会被拒绝）
dafeiyu ai             # AI 用量：订阅还剩多少、token 消耗
dafeiyu statusline     # 给 Claude Code 当状态栏命令：存下订阅额度，显示一行状态（-- 后面接原来的命令）
dafeiyu speedtest      # 测速：磁盘和网络（disk / net 只测一项，--size 256m|1g|4g，--path 测某个目录所在的磁盘）
dafeiyu tasks          # 任务看板：现在该做什么（tasks add / note / done / list / show，见上方任务看板）
```

`dafeiyu mcp` 是给 AI 工具用的 MCP 服务器，见上方 [AI 工具接入（MCP）](#ai-工具接入mcp)。

加 `--json` 输出机器可读的 JSON（`junk` `tree` `large` `apps` `leftovers` `projects` `disk` `monitor` `version` `trash` `ai` `speedtest` `tasks`），带 `schema` 版本号，字段只增不改，方便脚本和其他工具调用。从源码构建：`swift build -c release --product dafeiyu`。

## 项目结构

```
Sources/PomeloCore/          与 UI 无关的引擎（可单测）
  FS/                        getattrlistbulk 批量读目录、并行大小计算、删除引擎、路径安全检查
  Junk/                      清理规则（系统 / 应用与聊天软件 / 开发工具）与扫描、清理流程
  Analyzer/                  空间透镜：并行目录树扫描 + squarified treemap 布局
  Files/                     大文件、重复文件、相似照片（Vision）
  Apps/                      已安装应用索引、残留匹配、孤儿文件、卸载
  Projects/                  项目构建产物识别
  System/                    磁盘信息、权限检测、管理员命令、访达桥接
  Launcher/                  启动器的搜索匹配（拼音、首字母、缩写）、排序规则和使用分、快捷链接与网址识别、应用名字
  Mouse/                     鼠标增强：事件拦截与按键状态机、平滑滚动物理模型、合成手势、Mac Mouse Fix 设置导入
  Display/                   显示器亮度：DDC/CI、系统亮度、软件调暗，键盘亮度键
  Wallpaper/                 壁纸：Danbooru / 必应 / 维基共享资源的接口解析和分类，收藏、历史和本地文件管理
  Dev/                       开发环境：登录环境解析、工具链检测、体检、托管 env.sh、版本安装、项目版本声明；
                             扩展与包、MCP 配置、端口与服务；git 仓库、开发小工具、脚本命令
  MCP/                       MCP 服务器（JSON-RPC over stdio，新旧两代协议）和大肥鱼管家提供的工具（任务看板以外都只读）
  Tasks/                     任务看板：任务的格式（保留不认识的字段）、加锁读写、筛选和“现在该做什么”、时间写法、提醒排法
  AI/                        AI 用量：订阅额度（Codex 会话记录、Claude Code 状态栏、Persona）、token 账本（增量读取会话记录）
Sources/DafeiyuWidgetUI/     App 和桌面小组件共用：大肥鱼配色、小组件界面、快照格式
Sources/DafeiyuWidgets/      桌面小组件扩展（WidgetKit，沙盒）
Sources/Pomelo/              SwiftUI App（每个模块一个 ViewModel + View；Features/Launcher 是启动器，Features/Mouse 是鼠标增强）
Sources/PomeloCLI/           命令行工具（随 App 打包，--json 供脚本使用）
Tests/PomeloCoreTests/       单元测试
docs/                        官网（GitHub Pages）、截图、竞品调研 research.md
scripts/                     打包脚本、图标生成、界面翻译检查（l10n.py）、官网截图
Resources/                   Info.plist、图标（Icon/dafeiyu.png 是原图）、字体、Localization/（中英文 App 名和界面文字）、Widgets/（小组件的 Info.plist、权限和图片）
```

## 调研摘要

完整报告见 [`docs/research.md`](docs/research.md)（功能矩阵、三款开源工具的规则与路径、各类坑）。要点：

- **腾讯柠檬**：开源版内置规则只有 18 项 / 47 条路径，“100+ 应用专清”规则来自服务器、未开源；有微信 / QQ / 企业微信专清和相似照片；默认勾选“删除语言文件”（会破坏签名）。
- **CleanMyMac**：功能最全（智能扫描、空间透镜、大文件、重复与相似照片、卸载器、Xcode 垃圾、快照）。
- **Pearcleaner**：卸载与孤儿文件匹配最强，所有删除进废纸篓；但匹配过宽、默认全选，出现过误删用户数据的 issue。
- **Mole**：安全检查链最值得借鉴（进程占用、数据库 -wal/-shm、保护名单、预览与执行一致）；永久删除、无选择界面。
- **DaisyDisk / GrandPerspective**：空间可视化。**npkill / kondo**：项目构建产物。
- 三家开源工具都没有覆盖、但实际很占空间的：飞书内置浏览器的 CacheStorage（~30 GB）、自动更新器残留（ShipIt / Sparkle，GB 级）、旧版 CLI。大肥鱼管家都做了规则。

## 已知限制

- Time Machine 本地快照的大小无法精确统计；删除文件后若存在快照，空间要等快照删除后才真正释放。
- Docker Desktop 的虚拟磁盘不会在 prune 之后立刻变小。
- 管理员操作使用系统密码框（`osascript`），没有常驻的特权 Helper。
- 空间透镜扫描整块磁盘时，无权限目录（系统数据、其他用户）会计入“未能统计”。
- 系统的接口只能给当前桌面（空间）换壁纸；别的桌面要切过去时才同步。

## 许可

大肥鱼管家以 [MIT License](LICENSE) 开源。界面风格与部分控件改写自 [UI Moments](https://github.com/guanmo-ai/ui-moments)（MIT），字体为 Geist / Geist Mono（SIL OFL 1.1），鼠标增强的功能设计参考 [Mac Mouse Fix](https://github.com/noah-nuebling/mac-mouse-fix)（代码为独立实现），详见 [CREDITS.md](CREDITS.md)。

清理工具会删除文件：请先看清每一项再确认，重要数据请保留备份。
