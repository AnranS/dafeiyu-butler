**English** | [简体中文](README.zh-CN.md)

<p align="center">
  <img src="docs/assets/icon.png" width="128" alt="Dafeiyu icon">
</p>

<h1 align="center">Dafeiyu</h1>

<p align="center">
  <b>Your Mac butler</b> (大肥鱼管家) — disk cleanup, system monitoring, dev environment, AI usage and everyday tools in one native app.<br>
  Cleaning is conservative by default, explainable and recoverable.<br>
  <a href="https://anrans.github.io/dafeiyu-butler/?lang=en"><b>Website</b></a> ·
  <a href="https://anrans.github.io/dafeiyu-butler/guide.html?lang=en"><b>User guide</b></a> ·
  <a href="https://github.com/AnranS/dafeiyu-butler/releases/latest"><b>Download</b></a> ·
  <a href="CHANGELOG.md">Changelog</a>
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

Dafeiyu is a native macOS app written in SwiftUI + AppKit, with no third-party dependencies. On the cleaning side it **only cleans disks** — no antivirus, RAM "boosting", privacy wiping or login-item management. Every scan is read-only, and nothing is deleted until you confirm.
Around that it bundles the tools you reach for every day: a launcher, a task board, mouse and display controls, a dev-environment manager, AI usage tracking, and an MCP server so AI coding tools can see all of it.

The app speaks English and Simplified Chinese (Settings › General › Language). It used to be called **Pomelo** (柚子清理); upgrading keeps your settings and data.

This guide covers the **full GitHub edition**. The separate [Mac App Store target](Store/README.md) runs in a sandbox and offers Space Lens, Large Files and Duplicates for folders you choose.

## Features

One line each — the **[user guide](https://anrans.github.io/dafeiyu-butler/guide.html?lang=en)** walks through every module, the default selection rules and the FAQ.

**Clean up**
- **Smart Clean** — one scan over caches, logs, browsers, chat apps, developer tools, installers, iOS backups and local snapshots, pre-selected by safety level.
- **Space Lens** — a treemap of your home folder, a whole disk, an external drive or a network share; drill down to what's big.
- **Large Files · Duplicates · Similar Photos** — big and long-unused files; byte-identical copies (SHA-256); near-identical photos (on-device Vision).
- **Uninstaller** — removes an app with all its leftovers, or just resets its data; also finds leftovers of apps you already deleted.
- **Project Cleanup** — `node_modules`, `target`, `.venv`, `Pods`, `DerivedData`… only projects untouched for 30 days are pre-selected.

**Everyday tools**
- **System Monitor** — network, CPU, GPU, memory, temperature, fans, disk and AI quota in the menu bar; an hour of temperatures, fans, throttling, power flow, top apps, and heat / load alerts.
- **Fan control** — Quiet / Balanced / Max Cooling curves, your own curve or fixed speeds, with overheat and hand-back-to-macOS safeguards (requires the full app signed by a developer team).
- **Controls** — keep awake (display on / prevent sleep, with a timer), audio output and input switching with volume, quick switches, top energy users.
- **Startup Items** — apps opened at login plus user and system background items; disable and restore with one click (no file is deleted).
- **System Info** — model, chip, memory, displays, drives, network, security status and peripherals on one page; serial numbers and other identifiers are masked by default.
- **Launcher** (⌥Space) — apps (pinyin works), files, system commands, quicklinks, clipboard history, quick dev tools and your own scripts.
- **Tasks** — a personal kanban with due dates, reminders, checklists and a progress log that AI tools can read and update.
- **Notes** — Notion-style pages with a block editor (slash menu, to-dos, toggle headings, tables, a table of contents, file attachments, block colors, page mentions with backlinks, multi-block selection), templates and covers, and databases with status, relation, rollup and formula fields, five views (table, board, list, gallery, calendar), grouping and column totals. Each page is a Markdown file on this Mac; nothing goes online. Imports a Notion export, Markdown, CSV, Word, web pages and Evernote; exports Markdown, PDF and HTML. Search notes from the launcher, type "note …" to drop a line into your inbox, and let AI tools read and write them.
- **Mouse** — smooth scrolling, modifier scrolling and zoom, side-button and drag gestures for regular mice; imports Mac Mouse Fix settings.
- **Displays** — real hardware brightness for external monitors over DDC/CI, brightness keys included.
- **Speed Test** — disk sequential and 4K random read/write; network speed, responsiveness and latency against a nearby node.
- **Wallpaper** — 4K anime art, Bing and Wikimedia Commons picks and theme wallpapers; per display, portrait-aware, auto-change.

**For developers**
- **Dev environment** — every installed language version and the one in use, a PATH health check with fixes, install and switch versions.
- **Projects · Extensions & packages · Services & ports** — your git repos at a glance, editor extensions, Homebrew, global packages, MCP configs, ports and containers.
- **AI Usage** — Codex, Claude Code and Antigravity quota left, daily tokens for Claude Code, Codex and Antigravity, cost at API prices; desktop widgets; opt-in alerts when a Claude Code or Codex session is waiting for you or done
- **Terminals** (experimental) — every project and worktree gets its own terminals in Dafeiyu's own tmux server: a wall of live screens with agent status, type into any of them, attach in iTerm.
- **MCP server** — 28 tools that let Claude Code, Cursor, Codex and friends look at this Mac, work with your task board and notes, create or clean up git worktrees, and list your terminals.

**Looks** — clear glass over a slowly drifting starry sky, with a constellation at the bottom right of the window (or the theme's own background); dark or light, two character themes with six accents each. Animations stop with Reduce Motion.

## Install

```bash
curl -fsSL https://anrans.github.io/dafeiyu-butler/install.sh | bash
```

The script downloads the latest release, verifies its SHA-256, installs it to Applications and opens it. To update, quit Dafeiyu completely ("Quit" in the menu bar panel or ⌥⌘Q) and run it again.

Or download [Dafeiyu.zip](https://github.com/AnranS/dafeiyu-butler/releases/latest/download/Dafeiyu.zip), unzip it and drag Dafeiyu into Applications. The app in [version 2.3.1](https://github.com/AnranS/dafeiyu-butler/releases/tag/v2.3.1) is signed with Developer ID and notarized by Apple.

To scan protected locations such as Mail, Safari and the Trash, grant Full Disk Access in System Settings › Privacy & Security. You may need to grant it again after switching from an ad-hoc build.

## Build from source

Needs Xcode 26 or later; the app runs on macOS 14 and later.

```bash
git clone https://github.com/AnranS/dafeiyu-butler.git && cd dafeiyu-butler
./scripts/build_app.sh        # builds build/Dafeiyu.app (UNIVERSAL=1 for Apple Silicon + Intel)
./scripts/install_local.sh    # builds and replaces Dafeiyu in /Applications
swift test                    # unit tests
```

Signing, icons, translations, releases and the project layout are in the guide: [Building from source](https://anrans.github.io/dafeiyu-butler/guide.html?lang=en#source).

## Use with AI tools (MCP)

`dafeiyu mcp` is an MCP server for Claude Code, Cursor, Codex, Gemini CLI and other AI tools. Connect them in one click under Settings › Develop › AI tools (MCP), or add it to Claude Code yourself:

```bash
claude mcp add-json --scope user dafeiyu '{"command":"/Applications/Dafeiyu.app/Contents/Helpers/dafeiyu","args":["mcp"]}'
```

Eighteen tools are read-only (dev environment, projects, ports, services, packages, disk, system status, AI usage, tasks, notes, worktrees and terminals), with secrets masked. Four task tools — `create_task`, `update_task`, `log_progress`, `complete_task` — let an AI tool add tasks and log its progress on your board as it works. Four note tools — `create_note`, `append_to_note`, `update_note`, `add_database_row` — let it write notes and add database rows; before a page's content is replaced, the old version is kept in its history. Two additional tools can create Git worktrees and branches or remove clean, merged worktrees and their associated branches. See [AI tools (MCP)](https://anrans.github.io/dafeiyu-butler/guide.html?lang=en#mcp).

## Command line

The app ships a `dafeiyu` command at `/Applications/Dafeiyu.app/Contents/Helpers/dafeiyu`. `dafeiyu --help` lists everything — Smart Clean preview, disk usage, dev environment, ports, AI usage, speed test, `dafeiyu tasks`, `dafeiyu notes` and more, most with `--json`. Apart from `trash`, it never deletes anything. See [Command line & links](https://anrans.github.io/dafeiyu-butler/guide.html?lang=en#cli).

## Safety

- Only caches and logs that regenerate on their own are pre-selected. Things that are costly to download again are marked *Caution*; personal data is never pre-selected and goes to the Trash.
- iCloud Drive, Keychain, the Photos library, mail and chat databases, site data, and anything belonging to security, VPN, input method, password manager or cloud sync software are never touched.
- Every path is checked again right before deletion: protected and system folders and paths through symlinks are refused, and nothing follows symlinks or crosses mount points.
- Cleaning needs a press-and-hold to confirm, and admin rights are asked for once, only when needed. App bundles are never modified.

More in [Safety design](https://anrans.github.io/dafeiyu-butler/guide.html?lang=en#safety).

## Privacy & requirements

- macOS 14 or later, Apple Silicon and Intel. macOS 26 and later get the system Liquid Glass; older systems fall back to frosted glass.
- Scans and analysis run on your Mac. Nothing is uploaded and there are no analytics. The network is only used for the update check (GitHub, at most once a day, can be turned off), the wallpaper sources, the network speed test, and things you start yourself (installing a toolchain, `git fetch`, `brew upgrade`…). AI Usage reads local logs only, never login credentials.

## Credits & license

Dafeiyu is released under the [MIT License](LICENSE). The visual style and several controls are adapted from [UI Moments](https://github.com/guanmo-ai/ui-moments) (MIT); fonts are Geist / Geist Mono (SIL OFL 1.1); the mouse features are inspired by [Mac Mouse Fix](https://github.com/noah-nuebling/mac-mouse-fix) (independent implementation). See [CREDITS.md](CREDITS.md).

A cleaner deletes files: review every item before confirming, and keep backups of anything important.
