import AppKit
import PomeloCore
import SwiftUI

/// 启动器里的开发者条目：小工具（时间戳、JSON、Base64、颜色…）、端口、项目、脚本命令
@MainActor
final class LauncherDevCache {
    static let shared = LauncherDevCache()
    var scripts: [ScriptCommand] = []
    var ports: [ListeningPort] = []
    var portsAt = Date.distantPast
    var portsLoading = false
    private var scriptsLoading = false

    /// 在后台重新读脚本目录（打开启动器时不在主线程读文件）；有变化时回调
    func reloadScriptsInBackground(changed: @escaping @MainActor () -> Void) {
        guard !scriptsLoading else { return }
        scriptsLoading = true
        Task.detached(priority: .userInitiated) {
            let list = ScriptCommands.load()
            await MainActor.run {
                self.scriptsLoading = false
                guard list != self.scripts else { return }
                self.scripts = list
                changed()
            }
        }
    }
}

extension LauncherController {
    /// 打开启动器时调用：在后台重新读脚本，读到的和上次不一样时刷新列表
    func reloadDevItems() {
        LauncherDevCache.shared.reloadScriptsInBackground { [weak self] in
            // 脚本条目每次排列表时现建，不在根页面的缓存里：只要重画
            guard let self, self.mode == .root else { return }
            self.refreshFromBackground()
        }
    }

    // MARK: 小工具

    func devToolItems(_ q: String) -> [LauncherItem] {
        let clip = q.lowercased() == "json" ? NSPasteboard.general.string(forType: .string) : nil
        return DevTools.results(for: q, clipboard: clip).map { r in
            let multiline = r.value.contains("\n")
            let title = multiline ? L("\(r.subtitle)（\(r.value.split(separator: "\n").count) 行）") : r.value
            var actions = [LauncherAction(title: L("复制"), symbol: "doc.on.doc") {
                Self.copy(r.value)
                return .closeWithHUD(L("已复制"))
            }]
            for alt in r.alternatives {
                actions.append(LauncherAction(title: L("复制 \(alt.title)：\(alt.value.prefix(48))"), symbol: "doc.on.doc") {
                    Self.copy(alt.value)
                    return .closeWithHUD(L("已复制 \(alt.title)"))
                })
            }
            let color = r.colorHex.flatMap { UInt32($0.dropFirst(), radix: 16) }.map { Color(hex: $0) } ?? Theme.teal
            return LauncherItem(id: r.id, title: title, subtitle: multiline ? L("↩ 复制格式化后的内容 · ⌘↩ 复制压缩后的") : r.subtitle,
                                icon: .symbol(r.symbol, color), accessory: L("工具"), actions: actions)
        }
    }

    static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    // MARK: 端口（:3000、port 3000、端口 3000）

    func portItems(_ q: String) -> [LauncherItem] {
        let lower = q.lowercased()
        var digits: Substring?
        if lower.hasPrefix(":") { digits = lower.dropFirst() }
        for p in ["port ", "端口 ", "端口"] where lower.hasPrefix(p) { digits = lower.dropFirst(p.count) }  // l10n:keep 输入前缀
        guard let d = digits, let port = Int(d.trimmingCharacters(in: .whitespaces)), port > 0, port < 65536 else { return [] }
        let cache = LauncherDevCache.shared
        if Date().timeIntervalSince(cache.portsAt) > 3, !cache.portsLoading {
            cache.portsLoading = true
            Task.detached(priority: .userInitiated) {
                let list = Ports.listening()
                await MainActor.run {
                    cache.ports = list
                    cache.portsAt = Date()
                    cache.portsLoading = false
                    self.refreshFromBackground()
                }
            }
        }
        let hits = cache.ports.filter { $0.port == port }
        if hits.isEmpty {
            let pending = cache.portsLoading || cache.portsAt == .distantPast
            return [LauncherItem(id: "port:none", title: pending ? L("正在查找端口 \(port)…") : L("端口 \(port) 没有程序在监听"),
                                 subtitle: pending ? nil : L("↩ 在浏览器打开 http://localhost:\(port)"), icon: .symbol("network", Theme.sky), accessory: L("端口"),
                                 actions: [LauncherAction(title: L("打开 http://localhost:\(port)"), symbol: "safari") {
                                     if let url = URL(string: "http://localhost:\(port)") { NSWorkspace.shared.open(url) }
                                     return .close
                                 }])]
        }
        return hits.map { p in
            var actions = [
                LauncherAction(title: L("打开 http://localhost:\(port)"), symbol: "safari") {
                    if let url = URL(string: "http://localhost:\(port)") { NSWorkspace.shared.open(url) }
                    return .close
                },
            ]
            if let cwd = p.cwd {
                actions.append(LauncherAction(title: L("在访达中显示 \(Paths.display(cwd))"), symbol: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cwd)])
                    return .close
                })
            }
            if !p.isProtected {
                actions.append(LauncherAction(title: L("结束 \(p.process)（pid \(p.pid)）"), symbol: "xmark.octagon", destructive: true,
                                              confirm: LauncherConfirm(title: L("结束 \(p.process)？"), message: p.command ?? "pid \(p.pid)", button: L("结束"))) {
                    if let e = Ports.terminate(p, force: false) { return .toast(L("没能结束：\(e)")) }
                    LauncherDevCache.shared.portsAt = .distantPast
                    return .closeWithHUD(L("已结束 \(p.process)"))
                })
            }
            let place = p.container.map { L("容器 \($0)") } ?? p.cwd.map(Paths.display) ?? ""
            return LauncherItem(id: "port:\(p.pid):\(port)", title: "\(port) · \(p.process)", subtitle: "pid \(p.pid) · \(place)",
                                icon: .symbol("network", Theme.sky), accessory: L("端口"), actions: actions)
        }
    }

    // MARK: 项目

    func repoItems() -> [LauncherItem] {
        let repos = app.repos
        let editor = repos.editor?.name ?? L("默认应用")
        return repos.repos.map { r in
            let path = r.path
            var actions = [
                LauncherAction(title: L("用 \(editor) 打开"), symbol: "chevron.left.forwardslash.chevron.right") {
                    repos.open(path)
                    return .close
                },
                LauncherAction(title: L("在 \(repos.terminal?.name ?? L("终端")) 里打开"), symbol: "terminal") {
                    repos.openInTerminal(path)
                    return .close
                },
                LauncherAction(title: L("在终端里运行 Claude Code"), symbol: "sparkles") {
                    repos.openClaude(path)
                    return .close
                },
                LauncherAction(title: L("在访达中显示"), symbol: "folder") {
                    repos.reveal(path)
                    return .close
                },
                LauncherAction(title: L("复制路径"), symbol: "doc.on.doc", shortcut: .copyPath) {
                    Self.copy(path)
                    return .closeWithHUD(L("已复制路径"))
                },
            ]
            if let web = r.webURL, let url = URL(string: web) {
                actions.insert(LauncherAction(title: L("打开仓库网页"), symbol: "safari") {
                    NSWorkspace.shared.open(url)
                    return .close
                }, at: 4)
            }
            let detail = [r.branch.map { "⎇ \($0)" }, r.stacks.isEmpty ? nil : r.stacks.joined(separator: "·"), Paths.display(Paths.parent(path))]
                .compactMap { $0 }.joined(separator: "  ")
            return LauncherItem(id: "repo:" + path, title: r.name, subtitle: detail, icon: .file(path), accessory: L("项目"), actions: actions,
                                keys: searchKeys([r.name, r.stacks.joined(separator: " "), Paths.name(Paths.parent(path))]))
        }
    }

    // MARK: 脚本

    /// 脚本条目。需要参数的脚本：输入“标题 参数”时把后半段当参数
    func scriptItems(_ q: String) -> [LauncherItem] {
        LauncherDevCache.shared.scripts.map { s in
            var argument: String?
            if s.argument != nil {
                let lower = q.lowercased()
                for key in [s.title] + s.keywords where !key.isEmpty && lower.hasPrefix(key.lowercased() + " ") {
                    argument = String(q.dropFirst(key.count + 1)).trimmingCharacters(in: .whitespaces)
                    break
                }
            }
            let needsArg = s.argument != nil && (argument ?? "").isEmpty
            let subtitle = needsArg ? L("输入“\(s.title) \(s.argument!)”后回车") : (argument.map { L("参数：\($0)") } ?? s.subtitle ?? Paths.display(s.path))
            let run = LauncherAction(title: needsArg ? L("需要参数：\(s.argument!)") : L("运行"), symbol: "play.fill",
                                     confirm: s.confirm.map { LauncherConfirm(title: s.title, message: $0, button: L("运行"), destructive: false) }) { [weak self] in
                guard let self, !needsArg else { return .toast(L("在标题后面输入空格和\(s.argument ?? L("参数"))")) }
                return self.runScript(s, argument: argument)
            }
            let edit = LauncherAction(title: L("编辑脚本"), symbol: "pencil") { [weak self] in
                self?.app.repos.edit(s.path)
                return .close
            }
            let reveal = LauncherAction(title: L("在访达中显示"), symbol: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: s.path)])
                return .close
            }
            var keys = searchKeys([s.title] + s.keywords + [s.subtitle ?? ""])
            // 带参数时整句也算命中（参数每次都不一样，不进缓存）
            if let argument, !argument.isEmpty { keys = keys + SearchMatcher.indexedKeys(for: [q]) }
            return LauncherItem(id: "script:" + s.path, title: s.title, subtitle: subtitle,
                                icon: .symbol(s.icon ?? "terminal", Theme.purple), accessory: L("脚本"), actions: [run, edit, reveal], keys: keys)
        }
    }

    private func runScript(_ s: ScriptCommand, argument: String?) -> LauncherOutcome {
        let argv = ScriptCommands.argv(s, argument: argument)
        let env = app.devEnv.env ?? LoginEnvironment.current()
        // 没写 @dafeiyu.cwd 时在主目录里运行（和在终端里运行一致）
        let cwd = s.cwd ?? Paths.home
        switch s.mode {
        case .terminal:
            app.repos.runInTerminal(argv.map(Shell.quote).joined(separator: " "), cwd: s.cwd)
            return .close
        case .output:
            app.openMainWindow()
            app.tasks.run(s.title, argv: argv, env: env, cwd: cwd)
            return .close
        case .silent:
            let title = s.title
            let scheme = app.prefs.appearanceMode.colorScheme
            Task.detached {
                let lines = Locked([String]())
                let code = await DevRunner.stream(argv, environment: env.processEnvironment, cwd: cwd, cancel: CancelToken()) { l in
                    lines.withLock { $0.append(l) }
                }
                let first = lines.withLock { $0.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
                await MainActor.run {
                    let text = code == 0 ? (first.map { L("\(title)：\($0)") } ?? L("\(title) 完成")) : L("\(title) 失败（退出码 \(code)）")
                    LauncherHUD.show(String(text.prefix(80)), symbol: code == 0 ? "checkmark.circle.fill" : "xmark.octagon.fill", appearance: scheme)
                }
            }
            return .closeWithHUD(L("正在运行 \(title)…"))
        }
    }
}
