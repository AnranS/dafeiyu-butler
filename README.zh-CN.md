[English](README.md) | **简体中文**

<p align="center">
  <img src="docs/assets/icon.png" width="128" alt="大肥鱼管家图标">
</p>

<h1 align="center">大肥鱼管家</h1>

<p align="center">
  <b>你的 Mac 管家</b> —— 磁盘清理、系统监控、开发环境、AI 用量和日常效率工具，一个原生 App 全管了。<br>
  清理默认保守，可解释、可恢复。<br>
  <a href="https://anrans.github.io/dafeiyu-butler/?lang=zh"><b>官网</b></a> ·
  <a href="https://anrans.github.io/dafeiyu-butler/guide.html?lang=zh"><b>使用指南</b></a> ·
  <a href="https://github.com/AnranS/dafeiyu-butler/releases/latest"><b>下载</b></a> ·
  <a href="CHANGELOG.md">更新日志</a>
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

大肥鱼管家（Dafeiyu）是一个原生 macOS App，用 SwiftUI + AppKit 写成，没有第三方依赖。清理方面**只做磁盘清理**：不做杀毒、内存加速、隐私清理、启动项管理；扫描全部是只读的，删除前一定会让你确认。
除此之外，它还带着一套天天用得上的工具：启动器、任务看板、鼠标和显示器增强、开发环境管理、AI 用量统计，以及让 AI 编程工具读懂这台 Mac 的 MCP 服务器。

界面支持简体中文和 English（设置 › 通用 › 语言）。2.0 起由 **Pomelo 柚子清理** 更名而来，升级时设置和数据都会沿用。

以下介绍的是 **GitHub 完整版**。独立的 [Mac App Store 构建目标](Store/README.md) 在沙盒内提供空间透镜、大文件和重复文件清理，只处理手动选择的文件夹。

## 功能

这里每样只写一句；每个模块的详细用法、默认勾选规则和常见问题见 **[使用指南](https://anrans.github.io/dafeiyu-butler/guide.html?lang=zh)**。

**清理**
- **智能清理**：缓存、日志、浏览器、聊天软件、开发工具、安装包、iOS 备份、本地快照，一次扫描，按安全程度自动勾选
- **空间透镜**：用方块图看主目录、整块磁盘、外置硬盘或网络共享，逐层点进去找到占空间的大头
- **大文件 · 重复文件 · 相似照片**：又大又久没用的文件；SHA-256 逐字节比对的重复文件；在本机用 Vision 找出的相似照片
- **应用卸载**：连同全部残留一起卸载，也可以只清数据；还能扫出已删除应用留下的残留
- **项目清理**：`node_modules`、`target`、`.venv`、`Pods`、`DerivedData`……默认只勾 30 天没动过的项目

**日常工具**
- **系统监控**：菜单栏实时显示网速、CPU、GPU、内存、温度、风扇、磁盘和 AI 余量；一小时温度曲线、风扇、降频状态、电源流向、按应用的占用排行，过热和负载提醒
- **风扇控制**：静音 / 均衡 / 强力散热曲线、自己画的曲线或固定转速，过热自动拉满、到时交还给 macOS（需要带开发团队签名的完整版）
- **控制中心**：保持唤醒（屏幕常亮 / 不睡眠，可定时）、音频输入输出设备切换和音量、常用开关、最耗电的应用
- **开机自启项**：登录时打开的应用、用户和系统的后台启动项，一键停用和恢复（不删文件）
- **本机信息**：型号、芯片、内存、显示器、硬盘、网络、安全状态和外设一页看全，序列号这些标识默认打码
- **启动器**（⌥空格）：搜应用（支持拼音）、文件、系统命令、快捷链接、剪贴板历史、开发小工具和自己写的脚本
- **任务看板**：截止、提醒、清单和进展记录，AI 工具也能列任务、边做边记进展
- **笔记**：像 Notion 那样的页面和块编辑器（斜杠菜单、待办、折叠标题、表格、目录、附件、块的颜色、提到页面和反向链接、整块选中），
  模板和封面；数据库有状态、关联、汇总、公式这些字段，表格、看板、列表、画廊、日历五种视图，可以分组、在表格底下算合计。
  每页一个 Markdown 文件存在本机，不联网。能导入 Notion 导出的压缩包、Markdown、CSV、Word、网页和印象笔记，导出 Markdown、PDF 和 HTML；
  启动器里能搜笔记，打“记一笔 …”直接记进收件箱，AI 工具也能读写
- **鼠标增强**：给普通鼠标平滑滚动、修饰键滚动和缩放、侧键和拖动手势；可以导入 Mac Mouse Fix 的设置
- **显示器**：通过 DDC/CI 调外接显示器的硬件亮度，键盘亮度键也能用
- **测速**：磁盘顺序和 4K 随机读写；网速、网络响应能力和延迟，默认连就近节点
- **壁纸**：4K 二次元插画、必应和维基精选、主题壁纸；分主屏副屏、认横竖屏，定时自动换

**开发者**
- **开发环境**：各语言装了哪些版本、哪个在生效，PATH 体检一键修复，安装和切换版本
- **项目 · 扩展与包 · 服务与端口**：git 仓库状态一览，编辑器扩展、Homebrew、全局包、MCP 配置，监听端口和容器
- **AI 用量**：Codex、Claude Code、Antigravity 的订阅额度还剩多少，Claude Code、Codex、Antigravity 每天的 token 和按 API 价格折算的费用；另有桌面小组件；Claude Code、Codex 的会话在等你、做完了时提醒（要自己打开），开发环境页还能看各个编程智能体命令行的版本和登录状态
- **终端**（实验）：每个项目、worktree 有自己的一组终端（跑在大肥鱼管家自己的 tmux 里），一面墙看实时画面和智能体状态，点开就能打字，随时在 iTerm 里接上
- **MCP 服务器**：28 个工具，让 Claude Code、Cursor、Codex 等看懂这台 Mac，一起用你的任务看板和笔记，还能新建、清理 git worktree，看看终端

**界面**：通透的玻璃，背景是慢慢漂移的星空，窗口右下方画着一个星座（也可以换回形象主题自己的背景）；深浅两色，两套形象主题、每套六种主题色。开启“减弱动态效果”后动画全部停下。

## 下载安装

```bash
curl -fsSL https://anrans.github.io/dafeiyu-butler/install.sh | bash
```

在“终端”里运行这一行：下载最新版、校验 SHA-256、安装到“应用程序”并打开。以后更新，先彻底退出大肥鱼管家（菜单栏面板的“退出”或 ⌥⌘Q），再运行一次。

也可以下载 [Dafeiyu.zip](https://github.com/AnranS/dafeiyu-butler/releases/latest/download/Dafeiyu.zip)，解压后把大肥鱼管家拖进“应用程序”。[2.3.1 版](https://github.com/AnranS/dafeiyu-butler/releases/tag/v2.3.1)已使用 Developer ID 签名并通过 Apple 公证。

如需扫描邮件、Safari、废纸篓等受保护位置，可在“系统设置 › 隐私与安全性 › 完全磁盘访问权限”中添加大肥鱼管家。从临时签名升级后，可能需要重新授权。

## 从源码构建

需要 Xcode 26 及以上；生成的 App 在 macOS 14 及以上运行。

```bash
git clone https://github.com/AnranS/dafeiyu-butler.git && cd dafeiyu-butler
./scripts/build_app.sh        # 生成 build/Dafeiyu.app（UNIVERSAL=1 生成 Apple 芯片 + Intel 通用版）
./scripts/install_local.sh    # 构建并替换“应用程序”里的大肥鱼管家
swift test                    # 单元测试
```

签名、图标、界面翻译、发布和项目结构见使用指南的 [从源码构建与参与开发](https://anrans.github.io/dafeiyu-butler/guide.html?lang=zh#source)。

## 接入 AI 工具（MCP）

`dafeiyu mcp` 是给 Claude Code、Cursor、Codex、Gemini CLI 等 AI 工具用的 MCP 服务器。在 设置 › 开发 › AI 工具接入 里一键接入，或者自己加到 Claude Code：

```bash
claude mcp add-json --scope user dafeiyu '{"command":"/Applications/Dafeiyu.app/Contents/Helpers/dafeiyu","args":["mcp"]}'
```

其中 18 个工具只读（开发环境、项目、端口、服务、扩展与包、磁盘、系统状态、AI 用量、任务、笔记、worktree 和终端），密钥会打码；另外 4 个任务工具（`create_task`、`update_task`、`log_progress`、`complete_task`）让 AI 工具往你的任务看板里建任务、边做边记进展，4 个笔记工具（`create_note`、`append_to_note`、`update_note`、`add_database_row`）让它新建笔记、追加内容、往数据库里加一行，整段改写之前会把原来的版本留进历史版本。另有两个 worktree 工具，可创建分支和工作目录，或移除干净且已合并的工作目录及对应分支。详见 [AI 工具接入（MCP）](https://anrans.github.io/dafeiyu-butler/guide.html?lang=zh#mcp)。

## 命令行

App 里带着一个 `dafeiyu` 命令，位置是 `/Applications/Dafeiyu.app/Contents/Helpers/dafeiyu`。`dafeiyu --help` 列出全部命令：智能清理预览、磁盘占用、开发环境、端口、AI 用量、测速、`dafeiyu tasks`、`dafeiyu notes` 等，多数支持 `--json`。除了 `trash` 以外不删除任何东西。详见 [命令行与链接](https://anrans.github.io/dafeiyu-butler/guide.html?lang=zh#cli)。

## 安全

- 只有能自动重新生成的缓存和日志默认勾选；重新下载代价大的标为“谨慎”；个人数据默认不勾，并且先移到废纸篓。
- 永不触碰 iCloud 云盘、钥匙串、照片图库、邮件和聊天记录数据库、站点数据，以及安全、VPN、输入法、密码管理、网盘同步类软件的任何数据。
- 删除前再检查一遍每个路径：受保护目录、系统目录、经过符号链接的路径一律拒绝，遍历时不跟随符号链接、不跨越挂载点。
- 清理要按住按钮约 1 秒确认；管理员权限只在需要时问一次；不修改 App 本体。

完整说明见 [安全设计](https://anrans.github.io/dafeiyu-butler/guide.html?lang=zh#safety)。

## 隐私与系统要求

- macOS 14 及以上，Apple 芯片和 Intel 都支持。macOS 26 及以上显示系统的液态玻璃，更早的系统退回毛玻璃。
- 扫描和分析都在本机完成，不上传任何数据，也没有统计。只有这些时候联网：检查更新（向 GitHub 查版本号，一天最多一次，可以关掉）、壁纸的图源、网络测速，以及你自己发起的操作（安装语言版本、`git fetch`、`brew upgrade`……）。AI 用量只读本机的记录，不读登录凭据。

## 致谢与许可

大肥鱼管家以 [MIT License](LICENSE) 开源。界面风格与部分控件改写自 [UI Moments](https://github.com/guanmo-ai/ui-moments)（MIT），字体为 Geist / Geist Mono（SIL OFL 1.1），鼠标增强的功能设计参考 [Mac Mouse Fix](https://github.com/noah-nuebling/mac-mouse-fix)（代码为独立实现），详见 [CREDITS.md](CREDITS.md)。

清理工具会删除文件：请先看清每一项再确认，重要数据请保留备份。
