<p align="center">
  <img src="docs/assets/icon.png" width="128" alt="Dafeiyu icon">
</p>

<h1 align="center">Dafeiyu</h1>

<p align="center">
  <b>Your Mac butler</b> (大肥鱼管家) — disk cleanup, system monitoring, dev environment, AI usage and everyday tools in one native app.<br>Cleaning is conservative by default, explainable and recoverable.<br>
  <a href="https://anrans.github.io/dafeiyu-butler/?lang=en"><b>Website</b></a> ·
  <a href="https://anrans.github.io/dafeiyu-butler/guide.html?lang=en"><b>User guide</b></a> ·
  <a href="README.md">简体中文</a>
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111?logo=apple">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-SwiftUI%20%2B%20AppKit-F05138?logo=swift&logoColor=white">
  <img alt="Apple Silicon / Intel" src="https://img.shields.io/badge/arch-Apple%20Silicon%20%7C%20Intel-555">
  <img alt="License MIT" src="https://img.shields.io/badge/license-MIT-6366F1">
</p>

<p align="center">
  <img src="docs/assets/clean-dark-en.png" width="860" alt="Smart Clean (dark)">
</p>

Dafeiyu is written in SwiftUI + AppKit with no third-party dependencies, and runs on Apple Silicon and Intel Macs (macOS 14+).
**On the cleaning side it only cleans disks** — no antivirus, RAM "boosting", privacy wiping or login-item management. Every scan is read-only, and nothing is deleted until you confirm.
It also ships everyday productivity tools: a launcher, clipboard history, mouse enhancements (smooth scrolling, side buttons and drag gestures), display brightness control and wallpapers.
For developers it manages the local dev environment (toolchain overview, PATH health check, installing and switching versions), projects, editor extensions and packages, ports and background services — and exposes them to Claude Code and other AI tools over MCP.
The interface is clear glass over a slowly turning starry sky, with a constellation drawn at the bottom right of the main window (the twelve zodiac constellations, Orion and the Big Dipper — pick one, follow the date, or rotate; choose in the palette at the top of the sidebar or Settings › General › Appearance, or switch back to the theme's deep-sea / Naijie background).

> Since 2.0, **Pomelo** is called **Dafeiyu** (大肥鱼管家, “Big Fat Fish the Butler”); the icon is Dafeiyu, the rice-loving whale maid. Upgrading keeps your settings, system permissions and data (cleaning history, clipboard history, script commands), and old `pomelo://` links still work.

> **New in 2.1:** **AI usage** (how much of your Codex, Claude Code and other subscriptions' 5-hour / weekly limits is left and when they reset, plus daily token usage) and **desktop widgets** (AI Quota, Tokens Today, Mac Status); the colors are now Dafeiyu's sea-blue palette; the menu bar disk item can show the remaining percentage.

> **New in 2.2:** **Speed test** (disk sequential / 4K random read and write; network speed, responsiveness and latency), **notifications** (AI limits nearly used up, used up, burning too fast or reset; low disk space), **update check** and **scheduled cleanup** (off by default; only safe caches and logs). AI usage now shows an **estimated cost at API prices** and **usage by project**, and the first read shows recent activity first. The menu bar can show **AI quota left**. A new **Develop** desktop widget shows listening ports and projects with uncommitted changes. Primary buttons are easier to read in light mode. Memory use is much lower: the menu bar text is now drawn on the CPU instead of holding about 270 MB of GPU memory, and the main window's interface is released a minute after you close it (about 70 MB in the background, down from a range of 170–440 MB).

> **Languages:** the app speaks English and Simplified Chinese. It follows your macOS language by default; switch any time in Settings › General › Language (语言) — the command-line tool and the MCP server follow the same setting. (When upgrading from Pomelo 1.x, which was Chinese-only, the app stays in Chinese until you pick a language.) Labels in this README sometimes give the Chinese UI text in parentheses.

## Screenshots

| System monitor (dark) | Light mode |
|---|---|
| <img src="docs/assets/monitor-dark-en.png" alt="System monitor, dark"> | <img src="docs/assets/monitor-light-en.png" alt="System monitor, light"> |
| <img src="docs/assets/clean-light-en.png" alt="Smart Clean, light"> | Live menu bar monitor:<br><br><img src="docs/assets/menubar.png" width="320" alt="Menu bar monitor"> |

Desktop widgets (sample data):

| Dark | Light |
|---|---|
| <img src="docs/assets/widgets-dark-en.png" alt="Desktop widgets, dark"> | <img src="docs/assets/widgets-light-en.png" alt="Desktop widgets, light"> |

> The screenshots use the default sea-blue accent; switch accents with the palette button in the sidebar.

## Features

See the **[user guide](https://anrans.github.io/dafeiyu-butler/guide.html?lang=en)** for step-by-step usage, default selection rules and the FAQ.


| Module | What it does |
|---|---|
| **Smart Clean** (智能清理) | One scan finds everything cleanable, grouped by category: app caches, browser caches, chat & office apps (Feishu/Lark, WeChat, QQ, WeCom, DingTalk, Telegram), developer tools (Xcode, simulator runtimes, device support, npm / pnpm / pip / uv / Gradle / Go / Cargo / CocoaPods / Homebrew / Docker / Android emulators…), logs & crash reports, temporary files, installers & firmware, Trash, mail attachments, iOS backups and Time Machine local snapshots. Detects Chromium/Electron apps (Chrome, Feishu, Notion, Cursor, VS Code…) and their offline web caches, plus auto-updater leftovers (ShipIt / Sparkle / old CLI versions). |
| **Space Lens** (空间透镜) | Scans your home folder or a whole disk in parallel and shows a two-level treemap plus a sorted list. Drill down level by level to find what really takes up space; Quick Look, Reveal in Finder and delete from there. External drives, USB sticks, SD cards and network shares work too: "Other disks" (其他磁盘) on the start page lists each one with its free space and an Analyze button (APFS, HFS+, ExFAT, FAT, read-only NTFS, SMB); the sidebar and the menu bar panel show how much is left on them as well. |
| **Large Files** (大文件) | Finds files from ≥ 50 MB up to 5 GB, filtered by kind, location (my files / app data) and last-used date; press Space for Quick Look. Photo libraries cannot be deleted here. |
| **Duplicates** (重复文件) | Three-stage comparison: size → head/tail hash → full SHA-256. Recognizes APFS clones (deleting them frees nothing), skips git repos, dependency/build folders and libraries, auto-selects only photos/videos/documents/installers, and always keeps at least one copy per group. |
| **Similar Photos** (相似照片) | On-device analysis with Vision feature prints finds bursts, re-saves and slight crops, keeping the highest-resolution photo in each group. |
| **Uninstaller** (应用卸载) | Lists apps with size and last-used date, finds every related file by bundle ID, name and Team ID (containers, caches, preferences, launch agents, crash reports…) with a confidence label, supports "clear data only (reset app)", and has a scan for leftovers of already-deleted apps. |
| **System Monitor** (系统监控) | A menu bar monitor showing network speed / CPU / GPU / memory / temperature / free disk space or remaining percentage / AI quota left / AI output speed (your choice). The theme avatar sits to the left of the numbers; right-click the menu bar icon to collapse the numbers to just the avatar, and again to expand. Clicking it opens a panel with disk & one-click clean, CPU & GPU usage, performance/efficiency cores, memory composition & pressure, temperatures & fan speed, network, top processes and battery. The main window has a full monitor page: history charts, per-core load, GPU renderer/tiler, VRAM and a sortable, searchable process table. |
| **Project Cleanup** (项目清理) | Finds `node_modules`, `target`, `build`, `.gradle`, `.venv`, `Pods`, `.next`, `DerivedData` and friends in your code folders (only next to a matching marker such as `package.json` or `Cargo.toml`), grouped by git repo; only projects untouched for 30 days are pre-selected. |
| **Tasks** (任务) | A personal task board: To Do / In Progress / Blocked / Done columns; drag cards to change status and order. Due date (optionally with a time), reminder, priority, tags, project, checklist and progress log on one card; overdue in red, due soon in amber. macOS notifications at the reminder time with "Complete" and "Remind in 1 hour" right on the notification, plus an optional daily digest. Claude Code, Cursor, Codex and other AI tools can list your tasks, tell you what to do next, create tasks and log progress as they work over MCP; changes show up on the board right away (marked "AI"). Also available as `dafeiyu tasks`. See [Task board](#task-board) below. |
| **Launcher** (启动器) | Global hotkey ⌥Space: search apps (pinyin and initials work), System Settings panes, files, system commands (including volume, media playback and quit all apps) and Dafeiyu’s modules, open URLs directly, quicklinks and web search, plus clipboard history; it remembers what you picked for what you typed; for developers also your projects, quick tools (timestamps, JSON, Base64, colors, ports…) and your own script commands. See [Launcher](#launcher) below. |
| **Mouse** (鼠标增强) | Makes a regular mouse feel like a trackpad: smooth scrolling (with momentum and trackpad simulation), hold ⇧ / ⌥ / ⌃ / ⌘ for horizontal / precise / fast scrolling and zoom, side buttons for back / forward, drag with a side button to switch Spaces, and custom click / double-click / hold / drag / scroll actions for the middle and side buttons. Imports Mac Mouse Fix settings in one click. See [Mouse](#mouse) below. |
| **Dev environment** (开发环境) | For Node, Python, Rust, Go, Java, .NET, Ruby, Deno, Bun, Swift / Xcode and the Android SDK: the version your terminal actually uses, every installed version, where it came from and how big it is; a PATH health check (duplicates, missing dirs, Homebrew shadowed by system commands, pip/python mismatch, unregistered JDK…) with one-click fixes; install / switch / remove versions (official Node and Go builds, uv for Python, rustup for Rust) with defaults written to a managed env.sh. See [Dev environment](#dev-environment) below. |
| **Projects** (项目) | Finds every git repo in your code folders with branch, changes, unpushed commits, tech stack, and whether the versions declared in `.nvmrc`, `.python-version`, `go.mod` etc. are installed; open in VS Code / Cursor / Xcode and friends, open a terminal, run Claude Code, `git fetch` / `pull`. Type a project name in the launcher to open it. See [Projects, quick tools and script commands](#projects-quick-tools-and-script-commands) below. |
| **Extensions & packages** (扩展与包) | Editor extensions for VS Code, Cursor and friends (compare across editors, install into another one, clean up old versions left after updates); Homebrew (outdated, installed on request vs. dependency, who depends on what, upgrade, uninstall, cleanup); global npm / pnpm / bun / uv / pipx / cargo / go / dotnet packages; MCP servers configured in Claude Code, Claude Desktop, Cursor, VS Code, Windsurf, Gemini and Codex, copyable between tools. |
| **Services & ports** (服务与端口) | Listening ports with the owning process, full command line, project folder and Docker container, with open / stop actions; Docker and colima with containers grouped by compose project; Homebrew services; your LaunchAgents. |
| **AI tools (MCP)** | `dafeiyu mcp` is an MCP server: Claude Code, Cursor, Codex, Gemini CLI and other AI tools can query this Mac's dev environment and health check, projects, ports, services and containers, extensions and packages, disk and system status (10 read-only tools, secrets masked), and use your task board to list tasks and log progress (7 tools that only change Dafeiyu's own task board). One-click setup in Settings › Develop. See [AI tools (MCP)](#ai-tools-mcp) below. |
| **AI Usage** (AI 用量) | How much of your Codex, Claude Code and other subscriptions' 5-hour / weekly limits is left and when they reset, whether you're ahead of pace and when you'd run out at this rate; tokens used by Claude Code, Codex and Antigravity (Gemini) today / in 7 / 30 days, split by model and input / output / cache, with an estimated cost at API prices and a per-project breakdown. Notifies you when a limit is nearly or fully used. Reads local files only, never login credentials. See [AI usage](#ai-usage) below. |
| **Desktop widgets** | Four WidgetKit widgets (small and medium): AI Quota, Tokens Today, Mac Status, Develop (ports and uncommitted projects). See [Desktop widgets](#desktop-widgets) below. |
| **Speed Test** (测速) | Disk: writes a temporary file on the chosen disk and measures sequential and 4K random read/write (bypassing the system cache, with writes timed until they really reach the disk; the file is deleted right after). Network: macOS's built-in `networkQuality` measures download, upload, responsiveness (RPM) and idle latency, using the nearby test node by default. The last 20 results are kept. See [Speed test](#speed-test) below. |
| **Displays** (显示器) | Read and adjust brightness and contrast per display: external monitors via DDC/CI (real hardware brightness), built-in and Apple displays via the system, software dimming as a fallback. The keyboard brightness keys work on external monitors; also the menu bar panel, launcher ("亮度 60"), hotkeys and mouse buttons. See [Display brightness](#display-brightness) below. |
| **Wallpaper** (壁纸) | 4K only, landscape or portrait: all-ages anime art from Danbooru (default), years of Bing daily images, Wikimedia Commons featured pictures, and theme wallpapers drawn on your Mac in the two theme palettes, all filterable by category. Click a thumbnail for a large preview (zoom, browse, full screen); hover it to set it as your desktop, per display (main / secondary, portrait images on portrait displays) if you have several; change automatically every hour or day (optionally only from favorites); hide the notch behind a black strip; save to Pictures. See [Wallpaper](#wallpaper) below. |

## Safety design

The worst thing a cleaner can do is delete the wrong file. Dafeiyu is conservative, explainable and recoverable by default:

- **Tiered selection**: only caches and logs that regenerate automatically are selected by default (*Safe*, 可安全清理). Things that are expensive to download again (simulator runtimes, Gradle dependencies, AI models, JetBrains indexes…) are marked *Caution* (谨慎) and left unselected. Chat media, installers, device backups and Xcode archives are *Personal data* (个人数据): unselected, and **moved to the Trash** by default.
- **Never touched**: iCloud Drive, CloudKit, Keychain, the Photos library, mail and chat history databases (e.g. Feishu `messages.db`, WeChat `db_storage`), site data such as cookies / Local Storage / IndexedDB, the Yarn Berry global cache, `npx` / `pnpm dlx` caches; anything that belongs to security, device management, VPN, input method, password manager or cloud sync software (e.g. FeiLian, CorpLink, WeType, Defender, OneDrive); Office shared containers.
- **Path claiming**: specific rules (e.g. "Chrome cache") claim their paths first and generic rules (e.g. `~/Library/Caches/*`) automatically exclude claimed subfolders — the same data never shows up twice, and unchecking one item can't get it deleted by another.
- **Removal engine** (`Remover`): every path is re-checked by `PathSafety` right before deletion (protected, system and cloud folders, `..` and paths through symlinks are refused; "empty contents" and "delete folder" are judged separately). Traversal **never follows symlinks or crosses mount points**, skips sockets and other special files, and keeps recently modified files when an age filter applies.
- **Administrator rights**: system-level folders are only touched after you confirm, via a one-time system password prompt; only paths that actually failed are retried, and excluded subpaths are never crossed. It uses `find -xdev -delete` (no device crossing, no clearing of "locked" flags) rather than `rm -rf` as root, and moves to Trash with `mv -n` so nothing is ever overwritten.
- **Trash**: only items that were already in the Trash at scan time are emptied, and that happens first — personal data moved to the Trash in the same run is never emptied along with it.
- **Uninstalling**: the app and all its leftovers (including in system folders) go to the Trash and can be restored. When two copies share a bundle ID (e.g. Xcode and Xcode-beta), shared data is not pre-selected. Security and device-management software cannot be uninstalled here.
- **Running apps**: Dafeiyu asks you to quit browsers, Feishu and the like before cleaning their caches (and can quit them for you).
- **App bundles are never modified**: no language-file stripping or binary thinning (they break code signatures).
- **Duplicates / Similar Photos**: git repos and dependency folders are skipped, only photos, videos, documents and installers are auto-selected, and at least one item per group is always kept; every similar photo must be directly similar to the one being kept.
- **Independent review**: the deletion code went through an independent read-only safety review; all findings were fixed and covered by regression tests (`swift test`, 26 tests, deleting only inside temporary folders).

## Monitor data sources and overhead

Public, read-only system interfaces only: CPU from mach `host_processor_info`, memory from `host_statistics64` (same accounting as Activity Monitor), network from `sysctl NET_RT_IFLIST2` (physical interfaces only, so VPN tunnels aren't double-counted), disk I/O from IOKit `IOBlockStorageDriver`, GPU from IOKit `IOAccelerator` performance statistics, temperatures and fans from AppleSMC (read-only), processes from libproc (current user's processes only).

Each sample takes about 1–2 ms. The process list is only sampled while the panel or monitor page is open; purgeable space is slow to compute and refreshes every 30 seconds; temperatures are read every 4 seconds.

## Design

The layout follows [UI Moments](https://github.com/guanmo-ai/ui-moments) (MIT): a near-black page with "stage + caption strip" cards. On top of the original monochrome look, Dafeiyu raises the contrast and adds color — colors taken from Dafeiyu's sea-blue palette (deep sea in dark mode, sea mist in light mode; the app and the widgets share `Sources/DafeiyuWidgetUI/Palette.swift`), a sea-blue accent for buttons, switches and progress, fixed colors for CPU, GPU, memory, disk, network, temperature and battery, and safe / caution / danger status colors. Text uses Geist, numbers use Geist Mono, and the easing curve is `cubic-bezier(.16,1,.3,1)`. Several of the original controls were rewritten natively in SwiftUI — no web views, no dependencies:

- Breathing orb: the "Scan" button on the home page and indeterminate waiting states
- Tide progress: scans and cleanups with known progress
- Hold to confirm: the clean confirmation requires holding for about a second
- Ink switch: every toggle
- Leaf tabs: refresh interval, process sorting, uninstaller tabs
- Download ring: progress rings and the completion checkmark

**Liquid Glass**: the window shows a blurred desktop with soft colored glows behind it; the sidebar, cards, bottom action bar and menu bar panel are glass panels, and the primary buttons and scan orb are tinted glass. macOS 26 and later use the system Liquid Glass (`glassEffect`); older systems fall back to frosted materials.

**Themes**: the moon/sun button at the top of the sidebar switches dark and light; the palette button chooses the appearance (system / dark / light) and accent (sea blue, deep sea, sea mist, coral, sand, seaweed). The same options live under Settings › General › Appearance.

Continuous animations stop when "Reduce motion" is turned on in System Settings. See [CREDITS.md](CREDITS.md) for sources and licenses.

## Running in the background and at login

- The close button and ⌘W only hide the window; Dafeiyu keeps running (the menu bar monitor keeps working). Click the Dock icon or "Open main window" (打开主窗口) in the menu bar panel to bring it back.
- With the menu bar monitor on, Dock › Quit and ⌘Q also just close the main window and Dock icon while the menu bar keeps running. To quit completely, use "Quit" (退出) at the bottom of the menu bar panel or ⌥⌘Q. Shutdown, restart and logout are never blocked.
- On first launch Dafeiyu registers itself as a login item (`SMAppService`) and starts silently after login, without opening a window. Turn off "Launch at login" (开机自启) or "Keep running after closing the window" under Settings › General › Launch & Background (启动与后台).
- The login item is tied to the app's location: after moving `Dafeiyu.app` to Applications, toggle "Launch at login" off and on again in Settings.

## Download and install

**One command (recommended)** — run this in Terminal. It downloads the latest release, verifies its SHA-256, installs it to Applications and opens it:

```bash
curl -fsSL https://anrans.github.io/dafeiyu-butler/install.sh | bash
```

**Or download the DMG** from [Releases](https://github.com/AnranS/dafeiyu-butler/releases/latest) and drag Dafeiyu into Applications. Dafeiyu isn't signed with a paid Apple Developer ID, so macOS blocks the first launch: open System Settings › Privacy & Security and click "Open Anyway" near the bottom (only once), or run `xattr -dr com.apple.quarantine /Applications/Dafeiyu.app`.

> Each release has a different ad-hoc signature, so tick Dafeiyu under Full Disk Access again after updating. To update, quit Dafeiyu completely ("Quit" in the menu bar panel or ⌥⌘Q) and run the command above again.

Cutting a release: `./scripts/make_release.sh` produces `Dafeiyu.dmg`, `Dafeiyu.zip` and `SHA256SUMS.txt` in `build/release/`; upload them to a GitHub Release (fixed file names keep `releases/latest/download/…` pointing at the newest version).

## Build from source

Building requires Xcode 26 or later (Dafeiyu uses the Liquid Glass APIs from the macOS 26 SDK). The resulting app runs on macOS 14 and later, falling back to frosted glass on older systems.

```bash
git clone https://github.com/AnranS/dafeiyu-butler.git && cd dafeiyu-butler
./scripts/build_app.sh                 # builds build/Dafeiyu.app (native architecture)
UNIVERSAL=1 ./scripts/build_app.sh     # Apple Silicon + Intel universal binary
open build/Dafeiyu.app                  # run
cp -R build/Dafeiyu.app /Applications/  # install
./scripts/install_local.sh             # build and replace Dafeiyu in /Applications (uses a fixed Apple Development signature when available, so permissions survive rebuilds)
swift test                             # unit tests (only create/delete files in temporary folders)
```

**Grant Full Disk Access on first run**: System Settings › Privacy & Security › Full Disk Access → add Dafeiyu, then reopen it. Otherwise protected locations such as WeChat, Mail, Safari and the Trash cannot be scanned (since macOS 27, other apps' containers are denied by default).

> Builds use an ad-hoc signature by default, which changes on every rebuild, so you need to re-tick Dafeiyu under Full Disk Access after rebuilding.
> With a developer certificate you can sign with a stable identity: `SIGN_IDENTITY="Apple Development: Your Name" ./scripts/build_app.sh`.
>
> The icon is generated from the Dafeiyu artwork (`Resources/Icon/dafeiyu.png`) with `swift scripts/make_icon.swift Resources/AppIcon.icns docs/assets`, which also writes the website’s `icon.png`, `icon-256.png` and `favicon.png`.
>
> UI text: the source language is Chinese — SwiftUI `Text("…")` is localized automatically, everything else goes through `L("…")` — and the English lives in `Resources/Localization/en.lproj/Localizable.strings`. After changing UI text run `python3 scripts/l10n.py check`: it lists missing translations, Chinese literals not wrapped in `L()` and placeholder mismatches; `missing` / `merge` export and merge translations.

## Launcher

Press **⌥Space** anywhere (change it under Settings › Launcher (启动器)) to open a Spotlight / Raycast-style search panel:

- **Apps** — matches pinyin and initials (`wx` or `weixin` finds 微信 WeChat) as well as abbreviations (`vsc`); English names work on a Chinese system and vice versa (`calculator` finds 计算器), and so do old names (“System Preferences”). Apps bundled inside other apps (Instruments in Xcode, …) are found too. Open, reveal in Finder, copy path, quit, relaunch, or uninstall with Dafeiyu.
- **System Settings panes** — Sound, Bluetooth, General, Lock Screen… open the matching settings page directly.
- **Files** — searches your home folder through the Spotlight index (can be turned off in Settings), starting at 3 characters (or 2 Chinese characters). Open, reveal in Finder, copy path, analyze with Space Lens, or move to Trash.
- **Dafeiyu** — free disk space, and every module, either opened directly or opened with a scan started.
- **System commands** — lock screen, sleep, turn off display, toggle dark mode, volume up / down, mute, mute microphone, play / pause, next / previous track, show desktop, hide other apps, show / hide hidden files, empty Trash, eject all disks, quit apps, quit all apps, restart, shut down, log out. Anything that deletes files or closes apps asks first; “Quit All Apps” never quits Dafeiyu itself, Finder, or security software, VPNs and input methods.
- **URLs and quicklinks** — when the input looks like a URL (`github.com/apple`, `localhost:3000`), the top row opens it in the browser. Type “keyword text” to search a site directly (`bd 天气`, `gh swift`, `fy hello`); the end of the results offers web searches (“Search Baidu for …”). Presets: Baidu, Bing, GitHub, Bilibili, Zhihu and Translate (Youdao); add, edit or remove them under Settings › Launcher › Quicklinks — `{argument}` in the URL is replaced with what you type. Nothing goes over the network while you type; the browser opens only when you pick a row.
- **Clipboard history** — text, images and files you copy, searchable; ↩ pastes back into the app you came from. Stored only on this Mac (`~/Library/Application Support/Dafeiyu/Clipboard`, readable only by your user), kept 7 days by default. Password managers and content marked concealed / transient are never recorded. It can have its own hotkey, and can be turned off and cleared in Settings.

**Ranking**: the launcher remembers what you picked for what you typed. The rules, in order: quicklink keyword matches exactly > name matches exactly > you picked it with the same input within 17 days > you picked it with an input that starts with the current one within 17 days (typed `termi` for Terminal last time, so `te` puts Terminal first now) > match quality (exact / prefix / word prefix / contains / letters in order) > frecency (+100 per use, halving every 10 days) > apps first. The data stays on this Mac (`~/Library/Application Support/Dafeiyu/launcher-memory.json`).

**Settings › Launcher** also lets you switch to an English input source automatically when the launcher opens (ABC or any English source you pick; switched back when it closes), and keep the last search when you reopen within 15–90 seconds.

| Key | Action |
|---|---|
| ↑ ↓ (or ⌃P ⌃N) | Move |
| ↩ / ⌘↩ | Default action / second action |
| ⌘K | All actions; type to filter them (⌫ deletes, Esc clears the filter, then closes) |
| ⌘⇧C | Copy path |
| ⌃X | Move to Trash / delete this clipboard entry |
| ⌃⇧X | Clear clipboard history |
| ⌘W | Close |
| ⌘, | Open Settings |
| ⌫ (empty input) | Go back |
| Esc | Clear input → go back → close |

- Pasting directly needs Dafeiyu to be enabled under System Settings › Privacy & Security › Accessibility. Without it, the entry is copied and you press ⌘V yourself. The V key is looked up in your current keyboard layout, so pasting works with Dvorak and similar layouts.
- Play / pause, next / previous track and show desktop send simulated key presses and need the same Accessibility permission; volume, mute and microphone talk to the audio system directly and need no permission.
- Dark mode, restart, shut down and log out go through System Events; macOS asks for permission the first time.
- If the hotkey is already taken by another app (Raycast, Alfred, an input method…), Settings tells you so — pick a different one.

## Mouse

The **Mouse** (鼠标增强) page in the sidebar — off by default, switch it on at the top right. Only the scroll wheel and middle / side buttons of regular mice are handled; **trackpads, Magic Mouse and the left / right buttons are untouched**. Dafeiyu needs to be enabled under System Settings › Privacy & Security › Accessibility.

- **Smooth scrolling**: off / low / regular / high (with momentum); speed system / slow / medium / fast — faster flicks travel further, repeated quick flicks speed up progressively. The total distance always equals the number of wheel ticks; momentum only shapes how it stops. A click stops the glide.
- **Trackpad simulation**: scroll events carry trackpad phases (began / ended / momentum), so pages rubber-band at the edges.
- **Hold a modifier while scrolling** (configurable): ⇧ horizontal, ⌥ precise, ⌃ fast (about a screen per tick), ⌘ zoom (a real pinch gesture — smooth zoom in Safari, Preview, Maps, Figma).
- **Mouse buttons**: button + click / double click / hold / drag / scroll + optional modifiers → action. Actions include back / forward (automatically uses a three-finger swipe, side button or ⌘[ depending on the app), Mission Control, App Exposé, Show Desktop, Space left / right, Launchpad, Notification Center, Spotlight, Look Up, Screenshot, Smart Zoom, middle click, media keys, any keyboard shortcut, and Dafeiyu's launcher and clipboard history; drag gestures are "Spaces & Mission Control" and "Drag to scroll". "Press a mouse button to add" recognises the button for you.
- **Coming from Mac Mouse Fix**: on first launch Dafeiyu reads its settings (read-only) and lists anything unsupported. Running both at once conflicts, so Dafeiyu pauses while Mac Mouse Fix is running, and the page can disable it in one click.
- Toggle quickly from the top of the menu bar panel or the launcher (search "mouse"); exclude apps such as games or remote desktops.

Under the hood: a `CGEventTap` on its own thread plus a `CADisplayLink` animation synced to the display (one frame every 4.16 ms measured on a 240 Hz display). Scroll distances come from closed-form "constant speed + friction" curves; unit tests cover the scroll physics, trackpad phases, the button state machine and settings import. Feature design inspired by [Mac Mouse Fix](https://github.com/noah-nuebling/mac-mouse-fix); the code is an independent implementation — see [CREDITS.md](CREDITS.md).

## Dev environment

**Develop › Dev environment** (开发环境, ⌥⌘1). Dafeiyu first runs your login shell to get the same PATH as your terminal, then inspects each language:

- **Overview**: the version and path your terminal uses, every installed version (Dafeiyu / uv / rustup / Homebrew / system / nvm / pyenv / SDKMAN…) and its disk usage.
- **Health check**: shell startup time, duplicate or missing PATH entries, Homebrew sitting behind /usr/bin (so python3, pip3 resolve to the old system versions), commands installed more than once, pip3 not matching python3, JAVA_HOME vs java, a Homebrew JDK that /usr/libexec/java_home can't find, missing ANDROID_HOME or Command Line Tools, broken command links, git identity. Fixable items have a button that shows exactly what will change before running.
- **Managed env.sh**: Dafeiyu only edits a marked block of env.sh in your dev-environment folder (`DEVTOOLS_HOME`, default `~/Library/Developer/dev-environment`), backing it up first to `~/Library/Application Support/Dafeiyu/Backups`. PATH dedupe, Homebrew before system dirs, default Node / Go, JAVA_HOME and ANDROID_HOME live there; the block is safe to source repeatedly and is tested under both zsh and bash. After writing, Dafeiyu re-resolves the login environment to confirm it took effect.
- **Versions**: Node.js and Go from official builds (SHA-256 verified) into the dev-environment folder; Python via uv, Rust via rustup, JDKs via Homebrew. Set as default or remove. Download source: official or China mirrors (npmmirror, golang.google.cn, rsproxy, uv's Python mirror).
- **CLI**: `dafeiyu env`, `dafeiyu doctor` (both with `--json`).

## Extensions & services

- **Extensions & packages** (扩展与包, ⌥⌘3): editor extensions grouped by extension with the version in each editor; install into an editor that lacks it via its CLI; move leftover old versions to the Trash. Homebrew shows outdated packages, on-request vs. dependency and reverse dependencies, with upgrade (one or all), uninstall, `brew cleanup` and `brew autoremove`. Global packages can be upgraded or removed. MCP servers are grouped by name across tools (env and header values are never shown) and can be copied to other tools — via `claude mcp add-json` for Claude Code, or by writing the config file (backed up first) for the others.
- **Services & ports** (服务与端口, ⌥⌘4): listening ports refresh every 5 seconds (`lsof`), one row per process with its command line and working directory, colima / Docker forwards labelled with the container; open `http://localhost:port` or stop the process. System processes and security / VPN software can't be stopped from here. Containers can be started, stopped, restarted, removed or have their logs shown; colima can be started / stopped; Homebrew services and LaunchAgents can be stopped / started / restarted.
- Anything that changes something asks first and shows the exact command, then streams its output in the task console.
- **CLI**: `dafeiyu extensions`, `dafeiyu ports`, `dafeiyu services` (all with `--json`; MCP raw configs are left out of the JSON).

## Projects, quick tools and script commands

- **Projects** (项目, ⌥⌘2): finds every git repo (including worktrees) in your project folders (Settings › Develop, shared with Project Cleanup; your home folder by default), sorted by recent activity, recently opened or name. Each row shows the branch, number of changes, unpushed / unpulled commits (`git status --porcelain=v2`, lock-free and read-only), the tech stack, and declared versions — `.nvmrc`, `.node-version`, `package.json` engines, `.python-version`, `pyproject.toml` requires-python, `go.mod`, `rust-toolchain.toml`, `global.json`, `.tool-versions` and more — in red when no matching version is installed. Open in your editor (Xcode opens the .xcworkspace / .xcodeproj / Package.swift), open a terminal there, run Claude Code in it, open the repo's web page, `git fetch`, `git pull --ff-only`.
- **Projects in the launcher**: type a project name (pinyin and initials work); ↩ opens it in your editor, ⌘↩ in a terminal, ⌘K has Claude Code, Finder and the web page.
- **Quick tools in the launcher**: just type; ↩ copies the result, ⌘K shows other formats:
  - `now` / `ts`: current timestamp; a 10- or 13-digit timestamp → local time, UTC, ISO 8601; `2026-12-13 10:00` → timestamp
  - `uuid`; `b64 text`, `b64d …`, `url …`, `urld …`, `md5 …`, `sha1 …`, `sha256 …`, `hex 255`; text containing `%XX` is URL-decoded automatically
  - `0x1F`, `0b1010`, `0o17`: base conversion; `#6366f1`, `rgb(99 102 241)`: the color as HEX / RGB / HSL / SwiftUI / NSColor
  - paste JSON to pretty-print it (⌘↩ for one line); type `json` to format the JSON on the clipboard
  - `:3000`, `port 3000`, `端口 3000`: who is listening on that port; open it in the browser, reveal its folder or stop the process
- **Script commands**: put scripts in `~/Library/Application Support/Dafeiyu/Scripts` (Settings › Develop can open the folder and create an example) and they show up in the launcher. Metadata goes in the leading comments, one per line, value to the end of the line:

  ```bash
  #!/bin/zsh
  # @dafeiyu.title Restart local database
  # @dafeiyu.subtitle docker compose restart
  # @dafeiyu.icon arrow.clockwise
  # @dafeiyu.mode silent
  # @dafeiyu.argument service
  # @dafeiyu.confirm Really restart?
  # @dafeiyu.cwd ~/code/my-app
  docker compose restart "$1"
  ```

  `mode`: `silent` shows only the first output line as a notice, `output` streams everything to the task console (default), `terminal` runs it in a terminal window. `argument`: type "title argument" in the launcher. `confirm`: ask before running. `cwd`: working directory (home by default). There's also `keywords` (extra search terms). Scripts run in your login environment (same PATH as your terminal); files with `#!` are executed directly (made executable if needed), others run with `/bin/sh`.
- **CLI**: `dafeiyu repos [folders…]` lists repos with their status (with `--json`).

## AI tools (MCP)

`dafeiyu mcp` serves an [MCP](https://modelcontextprotocol.io) server over stdio, so AI coding tools can learn about this Mac without guessing or running a pile of commands. **Everything is read-only except the four task board write tools**: it inspects, it never installs, deletes, stops processes or edits configs. Secret-looking parts of command lines, LaunchAgents and MCP configs are masked, and env / header values from other tools' configs are never returned. The task write tools (`create_task`, `update_task`, `log_progress`, `complete_task`) only change Dafeiyu's own task file and cannot delete tasks; `tools/list` marks them `readOnlyHint: false`, `destructiveHint: false` so clients can decide whether to ask you first.

| Tool | Returns |
|---|---|
| `dev_environment` | For Node, Python, Rust, Go, Java, .NET, Ruby, Deno, Bun, Swift and the Android SDK: the version and path your terminal actually uses, every installed version and where it came from; shell, PATH, DEVTOOLS_HOME |
| `dev_doctor` | Health check: PATH, Homebrew shadowed by system commands, duplicate installs, pip/python mismatch, JDK, Android, git identity… with exact fix commands |
| `list_projects` | Git repos in your project folders: branch, stack, declared versions, last activity; filter by name, optionally with git status |
| `project_details` | One project: branch and changes, recent commits, whether declared versions are installed, ports started from that folder, build artifact sizes |
| `listening_ports` | Listening ports with process, command line, working directory and container |
| `dev_services` | Homebrew services, Docker / colima / OrbStack containers, LaunchAgents |
| `installed_packages` | Editor extensions, Homebrew, global packages, MCP servers configured in other AI tools |
| `disk_overview` | Free space (startup disk, plus external drives and network shares) and what Smart Clean can reclaim (by category), optionally project build artifacts |
| `system_status` | CPU, GPU, memory pressure, temperatures, network and disk throughput, battery, top processes |
| `ai_usage` | AI subscription quota: used / remaining, reset time, pace and time to run out for each window; tokens today / 7 / 30 days, top models over 7 days |
| `list_tasks` | Tasks on the task board (default: open ones plus those completed in the last 7 days), filterable by status, tag, project, text and due window (overdue / today / next 7 days) |
| `get_task` | Everything about one task: notes, checklist (with ids), progress log (who wrote each entry: app / mcp / cli), due date, reminder |
| `task_agenda` | What to do now: overdue, due today, in progress, next todo tasks (high priority first); blocked ones listed separately; with the current local time and a one-line suggestion |
| `create_task` | Create a task (title, notes, status, priority, due, reminder, tags, project, checklist); returns the existing one instead of a duplicate when an open task has the same title |
| `update_task` | Change any field; add / check / uncheck / remove checklist items; pass null to clear due, reminder or project |
| `log_progress` | Add a progress note (how an AI tracks its work), optionally ticking checklist items, setting a percentage or marking it blocked; a todo task moves to in progress |
| `complete_task` | Mark a task done, optionally with a closing note |

**Setup**: Settings › Develop › AI tools (MCP) lists the tools it detects with a "Connect" button — Claude Code via its own `claude mcp add-json --scope user`; Cursor, VS Code, Windsurf, Claude Desktop and Gemini CLI by writing their MCP config file, Codex by editing `~/.codex/config.toml` (an existing entry is updated in place), always with a backup first. "Test" actually launches the server, handshakes and lists the tools. Manual setup:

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

Protocol versions: 2026-07-28 (stateless, `server/discover`) plus 2025-11-25, 2025-06-18, 2025-03-26 and 2024-11-05 (`initialize` handshake). Logs go to stderr only; tool calls run in parallel in the background.

## Task board

The **Tasks** (任务) page in the sidebar (⌥⌘8, `dafeiyu://tasks`) is a personal kanban, for you and for your AI tools:

- **Board**: To Do / In Progress / Blocked / Done. Drag cards between columns and to reorder them; right-click to move, edit or delete (with confirmation). Cards show the title, priority (signal bars: high red, medium amber, low gray), due date (overdue red, today and tomorrow amber), reminder, tags, project, checklist progress and the latest progress note; an "AI" badge marks tasks last changed by an AI tool. The Done column shows the last 7 days by default.
- **Top**: overdue, due today, in progress and done this week (click the first two to filter); filters All / Today / Overdue / Next 7 Days / each tag; ⌘F searches titles, notes, tags, checklists and progress notes, ⌘N creates a task.
- **Editor**: click a card to edit the title, status, priority, due date (optionally with a time), reminder (with common presets), tags, project (a name or a local repository path), notes, checklist (check, rename, move up / down, delete; without a checklist you can set progress by hand) and the progress log (time, who, status changes). Saving writes only what you changed in the editor, so progress an AI tool logged in the meantime is kept.
- **Reminders**: a macOS notification at a task's reminder time (or at its due time when it has a due time but no reminder), with "Complete" and "Remind in 1 hour" buttons; clicking it opens the task. An optional daily digest (off by default) tells you how many tasks are due today and overdue. Both are in Settings › General › Notifications. Reminders are scheduled with the system (`UNCalendarNotificationTrigger`), not an app timer, and re-synced whenever the board changes (including changes from AI tools and the command line); finished or deleted tasks have their notifications removed.
- **AI tools**: once connected over MCP (Settings › Develop › AI tool integration), Claude Code, Cursor, Codex and others can answer "what should I do now" (`task_agenda`), create tasks and break them into checklists (`create_task`), log progress step by step while working (`log_progress`) and mark them done (`complete_task`). They can't delete tasks, and the progress log shows who wrote what.
- **Command line**: `dafeiyu tasks` (what to do now), `tasks list`, `tasks show <id>`, `tasks add "title" --due tomorrow --priority high --tag work`, `tasks note <id> "what got done" --check 1`, `tasks move <id> blocked`, `tasks done <id>`, all with `--json`. Times can be `2026-12-20`, `2026-12-20T15:00`, ISO 8601 with an offset, `today` / `tomorrow 15:00` / `今天` / `明天`, `+2h` or `in 3 days`.
- **Storage**: `~/Library/Application Support/Dafeiyu/Tasks/tasks.json` (readable JSON). The app, the command line and the MCP server are separate processes: every change takes a file lock, re-reads the latest file, applies the change and replaces the file atomically, so simultaneous edits never overwrite each other. The app watches the folder (file system events, no polling), so changes made elsewhere appear immediately. Fields and tasks it doesn't recognize (written by a newer version) are kept as they are; if the file can't be read at all it is saved aside as `tasks.json.corrupt-…` and the board starts empty, with a note on the page. Set `DAFEIYU_TASKS_FILE` to use another file when trying out MCP or writing scripts, without touching your real tasks.

## AI usage

The **AI Usage** page in the sidebar (⌥⌘5, `dafeiyu://ai`) has two parts:

- **Subscription quota**: how much of each account's 5-hour / weekly limits is left and when they reset. Usage is compared with an even pace over the window ("ahead of pace / behind pace / on pace"), with a warning when you'll run out before the reset at the current rate. The logic follows Persona's approach:
  - **Codex**: its session logs (`~/.codex/sessions`) include the limits, so they show up once you've used Codex.
  - **Claude Code**: it only passes the limits to its "status line command". Set `statusLine` in `~/.claude/settings.json` to `dafeiyu statusline` (the page has a copy button). It saves only the limits to `~/Library/Application Support/Dafeiyu/AIUsage/claude.json` and prints one line, "model · folder · 5h 23% · 7d 41%". If you already have a status line command, use `dafeiyu statusline -- your original command`. There are no subscription limits with an API key or a third-party gateway. Dafeiyu never edits settings.json itself.
  - **Persona**: if Persona is installed, its `~/.persona/usage/windows.json` is read too.
  - Windows of one account are merged by "window length + reset time" (Codex sessions running at the same time can report the same window's reset up to ten-odd minutes apart, so Codex allows up to 20 minutes). Samples older than 3 days and windows past their reset are hidden, and an account name that is an email is replaced by the service name.
- **Token usage**: tokens used by Claude Code (`~/.claude/projects`), Codex (`~/.codex/sessions`) and Antigravity CLI (`~/.gemini/antigravity-cli`, Google's coding agent, which runs Gemini) today / in the last 7 / 30 days, split by tool, model and input / output / cache write / cache read, with hourly and daily bar charts. Streamed duplicate lines and old messages copied into resumed sessions count once. Antigravity logs one line per model call; only the usage numbers at the start of that line are taken (model, input, cache hits, output, time), and the calls that compact the context count too. Session folders that were moved to another disk and linked back are still read, and the numbers already recorded stay when that disk is unplugged. On a Mac that has never run Antigravity, the extra column doesn't appear. The first read goes through several GB of logs (10–20 seconds); it reads the last 36 hours first so today's numbers show up right away, then finishes the rest in the background. After that only new content is read. Totals are kept in `~/Library/Application Support/Dafeiyu/AIUsage` (numbers only, no conversation content).
- **Estimated cost at API prices**: tokens are priced with each model's public API prices (USD per million tokens, with input, output, cache write and cache read priced separately). It's only a reference; subscriptions aren't billed this way. The built-in price table is in `Sources/PomeloCore/AI/AIPricing.swift` (updated 2026-12-14), and `~/Library/Application Support/Dafeiyu/AIUsage/prices.json` can override or extend it: `{"model id": {"input": 3, "output": 15, "cacheWrite": 3.75, "cacheRead": 0.3}}`. Models without a price are listed separately and left out of the totals. Only Anthropic and OpenAI prices are built in: Gemini models used through Antigravity aren't priced unless you add them to prices.json (leave off the reasoning-effort suffix `-low` / `-medium` / `-high` / `-xhigh`); Claude models used through Antigravity are priced at Anthropic's rates.
- **By project**: each session is assigned to the working folder it started in (for Antigravity it's looked up in its session index, reading only the workspace column); the page lists tokens and estimated cost per project for the last 7 days (right-click to show the folder in Finder).
- **Notifications**: one each when a limit reaches 80%, is used up, will run out before it resets at the current pace, or has reset (can be turned off in Settings › General › Notifications).

No login credentials are read or sent (no `~/.codex/auth.json`, no Keychain, no quota API calls). The menu bar panel has an "AI Quota" card, and the menu bar itself can show the quota left and the **AI output speed (TPS)** — tokens per second output by Claude Code, Codex and Antigravity on this Mac over the last 2 minutes, summed across concurrent sessions (estimated from the session logs: from the previous message or tool result to the end of the reply, including time to first token; the logs are only watched while this item is enabled); type "quota" or "usage" in the launcher; on the command line there's `dafeiyu ai` (with `--json`); over MCP, the `ai_usage` tool (with the cost estimate, without project paths).

## Desktop widgets

Right-click the desktop or Notification Center › "Edit Widgets…" and search for "Dafeiyu". All four widgets come in small and medium sizes, and clicking one opens the matching page:

- **AI Quota**: how much of the tightest limit is left and when it resets (the medium size lists the top three)
- **Tokens Today**: today's Claude Code, Codex and Antigravity tokens, plus a 7-day bar chart
- **Mac Status**: free disk space, memory, CPU, and how much Smart Clean's last scan can free
- **Develop**: listening ports (and which project is running on them) and projects with uncommitted changes. Only checked while this widget is on your desktop, at most every 10 minutes; projects come from the repositories the Projects page has found (the 40 most recently active)

Widgets run in the system sandbox and can only read the snapshot Dafeiyu writes to `~/Library/Application Support/Dafeiyu/Widgets/snapshot.json` (no emails or other account details); disk and memory are read live. While Dafeiyu runs it refreshes the snapshot every 10 minutes, and the widgets use the app's language. With an ad-hoc signed build the system may not load the widgets; `install_local.sh` signs with the Apple Development certificate from your keychain when there is one.

## Speed test

The **Speed Test** page in the sidebar (⌥⌘6, `dafeiyu://speedtest`; add `?run=disk`, `net` or `all` to start right away):

- **Disk**: pick a disk and a test file size (256 MB / 1 GB / 4 GB). Dafeiyu writes a temporary file there (in the system's temporary folder on the startup disk) and measures sequential write and read (8 MB blocks, best of several passes) and 4K random write and read (queue depth 1, 3 seconds each). Reads and writes bypass the system cache (`F_NOCACHE`), and write timing includes flushing to the disk (`F_FULLFSYNC`). The file is deleted right away, and any file left over from an interrupted test is removed first. The test won't run unless there's room for the file plus 2 GB (or 5% of the disk). The disk is busy while the test runs.
- **Network**: macOS's built-in `networkQuality` and Apple's speed test service, for up to 20 seconds. This uses hundreds of MB to several GB of data, so be careful on metered connections. The test node defaults to **Nearby node**: download, latency and responsiveness go to the CDN node the test domain resolves to near you; those nodes don't accept large uploads, so upload still goes to the Apple-assigned node. **Apple-assigned** follows Apple's configuration and sends everything to the single node it picks (from mainland China often Tokyo, with idle latency an order of magnitude higher). If the nearby node fails, the Apple-assigned node is used and the result says so. On the command line, `dafeiyu speedtest net --server apple` uses the Apple-assigned node. Responsiveness is how many round trips per minute (RPM) the connection manages while busy; higher means less lag: 1000 and up is high, 300–1000 medium, below 300 low.
- The last 20 results are kept in `~/Library/Application Support/Dafeiyu/SpeedTest/history.json`. In the launcher, type "speed test"; on the command line, `dafeiyu speedtest`.

## Notifications, update check and scheduled cleanup

- **Notifications**: AI limits (see above), and low disk space when less than 20 GB or 10% is left, at most once a day; clicking the notification opens Smart Clean and starts a scan; task reminders and the daily task digest (see [Task board](#task-board)). Each can be turned off in Settings › General › Notifications.
- **Update check**: a minute after launch and then every 6 hours, Dafeiyu checks the latest release on GitHub. A new version shows up at the top of the menu bar panel, and clicking it opens the download page (nothing is downloaded or installed automatically). Turn it off or check manually in Settings › About.
- **Scheduled cleanup** (off by default; turn it on in Settings › Cleanup): once a day or once a week, Dafeiyu scans in the background and cleans only the safe items that are checked by default (app caches, logs, temporary files, developer tool caches). It never touches the Trash, personal data, installers, mail attachments or device backups, never runs cleanup commands and never asks for an administrator password. Caches of apps that are open are skipped, and nothing runs in Low Power Mode. Every run is added to the cleanup history, with a notification when it frees more than 50 MB.

## Display brightness

The **Displays** (显示器) page (⌘0) lists every display with its resolution, refresh rate and control method, with brightness and contrast sliders:

- **External monitors**: DDC/CI sets the monitor's own hardware brightness (just like its buttons, no loss of quality). On Apple Silicon it talks I2C through IOAVService and pairs each display with its channel by IORegistry path, so two identical monitors never get mixed up. If nothing can be read, enable DDC/CI in the monitor's menu; some monitors lock brightness in HDR mode.
- **Built-in and Apple displays**: system brightness (same path as the brightness keys).
- **Neither available** (docks, DisplayLink, external displays on Intel Macs): software dimming — dims only, restored when Dafeiyu quits.
- **Keyboard brightness keys**: F1 / F2 adjust the external monitor under the pointer (or all displays), ⌥⇧ for fine steps; built-in and Apple displays stay with macOS. Needs Accessibility. Optional hotkeys, and an on-screen level indicator at the top right.
- **Elsewhere**: the brightness card in the menu bar panel; type "亮度 60" / "亮度 +10" in the launcher; mouse button actions; `dafeiyu://brightness?set=60` or `?step=-10` (optionally `&display=all` or part of a display name); `dafeiyu display`, `dafeiyu brightness 60 [display]`.

## Wallpaper

The **Wallpaper** (壁纸) page (⌥⌘7, `dafeiyu://wallpaper`, add `?next=1` to change right away). The feature set is inspired by the macOS wallpaper app Pap.er; the code is an independent implementation.

- **4K only**: landscape at least 3840×2160, portrait at least 2160×3840, with a screen-like aspect ratio (no panoramas or near-squares). Switch between **Landscape / Portrait**; it defaults to the display you're setting. Applying a portrait image to a landscape display shows a cropping hint — save it to Pictures for your phone instead.
- **Anime** (default): all-ages (rating:g) illustrations from [Danbooru](https://danbooru.donmai.us), with comics, reference sheets, text-heavy images, memes, black-and-white images, sketches and anything unsuited to a desktop filtered out, and only one image per set of variants. Categories: Popular (most liked in the last two months), All, Scenery, Night Sky, Cities, Snow & Ice, Plants, Girls, Original. You can also search a character or series; Chinese and Japanese names are looked up as Danbooru tags first (e.g. 初音未来 → `hatsune_miku`). Copyright belongs to the artists; for personal wallpaper use only, and every image links to its original post.
- **Bing**: Bing daily images. The last two weeks come from Bing; older ones are downloaded from Bing as UHD originals using the daily list kept on GitHub by [niumoo/bing-wallpaper](https://github.com/niumoo/bing-wallpaper) (about 2,100 images since February 2021, landscape only, only images Bing marks as wallpaper-usable). Categorized as Scenery, Mountains, Water, Snow & Ice, Night Sky, Plants, Animals, Cities, Architecture by words in the titles (some may be off); titles are searchable.
- **Wiki Featured**: Featured pictures on Wikimedia Commons, a fresh random batch per category: Picture of the Day, All, Scenery, Mountains, Water, Snow & Ice, Night Sky, Plants, Animals, Cities, Architecture, Interiors — landscape and portrait. Each card shows the author and license.
- **Theme**: Deep Sea / Sea Mist / Naijie Night / Cream, drawn locally at your screen resolution (at least 4K, landscape and portrait); "Shuffle the bubbles" redraws them.
- **Set as desktop**: hover a thumbnail and click "Set as wallpaper", or the button next to it to save straight to Pictures; with several displays, the "Set on" menu names each one (main / secondary, landscape / portrait) and "Identify" shows the label on each screen; on all displays, landscape images go on landscape displays and portrait images on portrait ones, and "Current wallpaper" shows each display's wallpaper in their real arrangement. macOS only changes the current desktop (Space); when you switch to another desktop that still shows a wallpaper set here, it's synced to the latest one, and wallpapers you set elsewhere are left alone.
- **Large preview**: click a thumbnail (or the expand button on hover, or the context menu) to view it across the whole window. The thumbnail shows right away and the original replaces it once downloaded; that download is reused when you set it as wallpaper, so it isn't fetched twice. Pinch, double-click or use the magnifier to zoom to actual pixels, then drag or two-finger scroll around; ← → browse (stepping past the last one loads the next batch), ↩ sets it as wallpaper, Esc or Space closes, and so does clicking outside the image. "Full screen" fills the whole screen the way it will look as your desktop; press any key to exit. If the current wallpaper was set here, click its preview to view it large too.
- **Auto-change**: every hour or day from the chosen source (Anime by default; Anime, Bing and Wiki pick from the category selected on the page, and the orientation follows the display, picking one for each orientation when displays are mixed; daily Bing with "All" uses that day's image); no downloads in Low Power Mode. Optionally switch to the matching theme wallpaper when the theme or light/dark appearance changes.
- **Notch**: optionally draw a black strip as tall as the menu bar across the top so the notch disappears.
- **Favorites and recent**: heart to favorite; "Recent" lists wallpapers you set; save to `~/Pictures/Dafeiyu`, reveal in Finder, open the source page.
- Wallpapers you set are stored in `~/Library/Application Support/Dafeiyu/Wallpapers` (up to 24 kept besides favorites); thumbnails are cached in `~/Library/Caches/Dafeiyu/Wallpapers`, and originals downloaded for the large preview in `~/Library/Caches/Dafeiyu/WallpaperPreviews` (up to 8). The network is used only while the page is open or auto-change is on, and requests carry no personal information. Image credits are in [CREDITS.md](CREDITS.md). In the launcher, type "换一张壁纸" (next wallpaper).

## `dafeiyu://` links

Other tools (Shortcuts, Alfred, Raycast, scripts) can open a Dafeiyu page or the launcher with a link. Links only open a page or start a scan — **they never delete anything**.

Three links change something: brightness (`brightness?set=` / `?step=`), starting a speed test (`speedtest?run=`) and changing the wallpaper (`wallpaper?next=1`). When another program sends one of these, Dafeiyu asks first: Don't Allow / Allow / Always Allow this source. Sources you always allow can be removed in Settings › General › Links. An `open` command in Terminal or a script exits right after sending, so it can't be identified and counts as "command line and scripts"; for scripts, `dafeiyu brightness 60` and `dafeiyu speedtest` are a better fit and don't go through links.

```bash
open "dafeiyu://junk?scan=1"                                # open Smart Clean and start scanning
open "dafeiyu://uninstaller?app=com.example.SomeApp"       # select an app in the Uninstaller
open "dafeiyu://monitor"                                    # system monitor
open "dafeiyu://clipboard"                                  # clipboard history
```

Pages: `junk` `spacelens` `large-files` `duplicates` `similar` `uninstaller` `projects` `monitor` `settings` `mouse` `display` `env` `repos` `extensions` `services` `ai` `speedtest` `wallpaper` `tasks` (`tasks?id=<task id>` opens that task), plus `launcher` and `clipboard`. `scan=1` works for Smart Clean, Space Lens, Large Files and Project Cleanup; `dafeiyu://settings?tab=dev` opens a settings tab (`general` `cleaning` `launcher` `dev` `about`).

## Command line

`dafeiyu` scans with the same engine and ships inside the app at `Dafeiyu.app/Contents/Helpers/dafeiyu`. Apart from `trash`, it **only prints results and never deletes anything** (`speedtest` writes a temporary file and deletes it when done; `tasks` only changes Dafeiyu's own task board):

```bash
alias dafeiyu=/Applications/Dafeiyu.app/Contents/Helpers/dafeiyu
dafeiyu junk -v        # Smart Clean preview (-v lists every location)
dafeiyu tree ~         # largest items in your home folder
dafeiyu large ~ 500    # files ≥ 500 MB
dafeiyu projects ~     # project build artifacts
dafeiyu leftovers com.example.SomeApp
dafeiyu disk           # disk capacity: startup disk, external drives, network shares (to analyze one: dafeiyu tree /Volumes/<name>)
dafeiyu trash <path>…  # move to Trash (recoverable; system and protected folders are refused)
dafeiyu ai             # AI usage: subscription quota left, token usage
dafeiyu statusline     # Claude Code status line command: saves subscription limits, prints one status line (put your original command after --)
dafeiyu speedtest      # speed test: disk and network (disk / net for just one, --size 256m|1g|4g, --path to test the disk a folder is on)
dafeiyu tasks          # task board: what to do now (tasks add / note / done / list / show, see Task board above)
```

`dafeiyu mcp` is the MCP server for AI tools, see [AI tools (MCP)](#ai-tools-mcp) above.

Add `--json` for machine-readable output (`junk` `tree` `large` `apps` `leftovers` `projects` `disk` `monitor` `version` `trash` `ai` `speedtest` `tasks`). Output carries a `schema` version and fields are only ever added, so scripts and other tools can rely on it. Build from source with `swift build -c release --product dafeiyu`.

## Project layout

```
Sources/PomeloCore/          UI-independent engine (unit-testable)
  FS/                        getattrlistbulk directory reading, parallel sizing, removal engine, path safety
  Junk/                      cleaning rules (system / apps & chat / developer tools), scan and clean pipeline
  Analyzer/                  Space Lens: parallel tree scan + squarified treemap layout
  Files/                     large files, duplicates, similar photos (Vision)
  Apps/                      installed-app index, leftover matching, orphans, uninstall
  Projects/                  project build-artifact detection
  System/                    disk info, permission checks, admin commands, Finder bridge
  Launcher/                  launcher search matching (pinyin, initials, abbreviations), ranking and frecency, quicklinks and URL detection, app names
  Mouse/                     mouse enhancements: event tap and button state machine, scroll physics, synthesized gestures, Mac Mouse Fix import
  Display/                   display brightness: DDC/CI, system brightness, software dimming, brightness keys
  Wallpaper/                 wallpaper: Danbooru / Bing / Wikimedia Commons parsing and categories, favorites, history and local files
  Dev/                       dev environment: login-shell environment, toolchain detection, health check, managed env.sh, installers, project version files;
                             extensions & packages, MCP configs, ports & services; git repos, quick tools, script commands
  MCP/                       MCP server (JSON-RPC over stdio, both protocol eras) and Dafeiyu's tools (read-only except the task board)
  Tasks/                     Task board: task format (keeps unknown fields), locked reads and writes, filters and "what to do now", date input, reminder planning
  AI/                        AI usage: subscription quota (Codex session logs, Claude Code status line, Persona), token ledger (incremental log reading)
Sources/DafeiyuWidgetUI/     Shared by the app and the widgets: Dafeiyu palette, widget views, snapshot format
Sources/DafeiyuWidgets/      Desktop widget extension (WidgetKit, sandboxed)
Sources/Pomelo/              SwiftUI app (one ViewModel + View per module; Features/Launcher is the launcher, Features/Mouse the mouse page)
Sources/PomeloCLI/           Command-line tool (bundled with the app; --json for scripts)
Tests/PomeloCoreTests/       unit tests
docs/                        website (GitHub Pages), screenshots, competitor research (Chinese)
scripts/                     packaging, icon generation, UI translation check (l10n.py), website screenshots
Resources/                   Info.plist, the icon (Icon/dafeiyu.png is the artwork), fonts, Localization/ (app name and UI text in Chinese and English), Widgets/ (widget Info.plist, entitlements and images)
```

## Research summary

The full report (in Chinese) is in [`docs/research.md`](docs/research.md): feature matrix, rules and paths of three open-source tools, and known pitfalls. Highlights:

- **Tencent Lemon**: the open-source build ships only 18 rules / 47 paths; the "100+ app-specific rules" come from a server and were never open-sourced. It has WeChat/QQ/WeCom cleaning and similar photos, and pre-selects "remove language files" (which breaks signatures).
- **CleanMyMac**: the most complete feature set (smart scan, Space Lens, large files, duplicates & similar photos, uninstaller, Xcode junk, snapshots).
- **Pearcleaner**: the strongest uninstall and orphan matching, everything goes to the Trash; but matching is broad and everything is pre-selected, with reported cases of deleting user data.
- **Mole**: the safety chain worth copying (open-file checks, database -wal/-shm, protection lists, preview identical to execution); deletes permanently with no selection UI.
- **DaisyDisk / GrandPerspective**: space visualization. **npkill / kondo**: project build artifacts.
- Big space consumers none of the three open-source tools cover: Feishu's embedded-browser CacheStorage (~30 GB), auto-updater leftovers (ShipIt / Sparkle, GB-scale), old CLI versions. Dafeiyu has rules for all of them.

## Known limitations

- The size of Time Machine local snapshots can't be measured precisely; if snapshots exist, deleted space is only freed once they are removed.
- Docker Desktop's virtual disk doesn't shrink immediately after a prune.
- Administrator operations use the system password prompt (`osascript`); there is no resident privileged helper.
- When Space Lens scans a whole disk, folders it can't read (system data, other users) are counted as "not measured".
- The system API only changes the wallpaper of the current desktop (Space); other desktops are synced when you switch to them.

## License

Dafeiyu is released under the [MIT License](LICENSE). The visual style and several controls are adapted from [UI Moments](https://github.com/guanmo-ai/ui-moments) (MIT); fonts are Geist / Geist Mono (SIL OFL 1.1); the mouse features are inspired by [Mac Mouse Fix](https://github.com/noah-nuebling/mac-mouse-fix) (independent implementation). See [CREDITS.md](CREDITS.md).

A cleaner deletes files: review every item before confirming, and keep backups of anything important.
