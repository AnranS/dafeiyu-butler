import AppKit
import PomeloCore
import SwiftUI

/// 设置 › 开发：项目目录、编辑器与终端、脚本命令、开发环境
struct DevSettingsForm: View {
    @Environment(AppModel.self) private var model
    @State private var scripts: [ScriptCommand] = []
    @State private var scriptError: String?

    var body: some View {
        @Bindable var prefs = model.prefs
        let repos = model.repos
        let env = model.devEnv
        Form {
            Section {
                FolderListEditor(paths: $prefs.projectRoots, message: L("选择放代码的文件夹"))
                LabeledContent("新 worktree 放在") {
                    HStack(spacing: 10) {
                        CodeChip(text: Paths.display(Paths.join(prefs.worktreeRoot, L("<仓库>/<名字>"))), size: 11.5)
                        Button("选择…") { pickWorktreeRoot() }
                        if prefs.worktreeRoot != Worktrees.defaultRoot {
                            Button("恢复默认") { prefs.worktreeRoot = Worktrees.defaultRoot }
                        }
                    }
                }
            } header: {
                Text("项目目录")
            } footer: {
                FooterNote(L("“项目”页和“项目清理”都在这些文件夹里找 git 仓库和构建产物，改完后到“项目”页点“重新扫描”。新建的 worktree（“项目”页、任务交给 AI、MCP 的 create_worktree）都放在上面这个位置，一个仓库一个文件夹。"))
            }

            Section("编辑器与终端") {
                if repos.editors.isEmpty {
                    Text("没有找到常用的编辑器（VS Code、Cursor、Zed、Xcode、JetBrains 系列…）").foregroundStyle(Theme.ink3)
                } else {
                    Picker("打开项目用", selection: Binding(get: { repos.editor?.id ?? "" }, set: { repos.preferredEditor = $0 })) {
                        ForEach(repos.editors) { Text($0.name).tag($0.id) }
                    }
                }
                Picker("终端", selection: Binding(get: { repos.terminal?.id ?? "" }, set: { repos.preferredTerminal = $0 })) {
                    ForEach(repos.terminals) { Text($0.name).tag($0.id) }
                }
            }

            TerminalPageSettings()

            Section {
                LabeledContent("文件夹") {
                    HStack(spacing: 10) {
                        CodeChip(text: Paths.display(ScriptCommands.directory), size: 11.5)
                        Button("打开") { openScriptsFolder() }
                    }
                }
                ForEach(scripts) { s in
                    HStack(spacing: 10) {
                        Image(systemName: s.icon ?? "terminal").foregroundStyle(Theme.ink3).frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.title)
                            Text("\(Paths.name(s.path)) · \(s.mode.title)\(s.argument.map { L(" · 参数：\($0)") } ?? "")")
                                .font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
                        }
                        Spacer()
                        Button("编辑") { edit(s.path) }
                    }
                }
                HStack(spacing: 10) {
                    if scripts.isEmpty { Text("还没有脚本").foregroundStyle(Theme.ink3) }
                    Spacer()
                    Button("新建示例脚本") { createExample() }
                    Button("重新读取") { scripts = ScriptCommands.load() }
                }
                if let scriptError {
                    Text(scriptError).font(.uiCaption).foregroundStyle(Theme.warn)
                }
            } header: {
                Text("脚本命令")
            } footer: {
                FooterNote(L("这个文件夹里的脚本会出现在启动器里（⌥空格 后输入脚本名）。在脚本开头的注释里写 @dafeiyu.title、@dafeiyu.mode（silent 只提示结果 / output 显示输出 / terminal 在终端里运行）、@dafeiyu.argument（需要参数）、@dafeiyu.confirm（运行前确认）等，示例脚本里有完整说明。"))
            }

            MCPIntegrationSection()

            AgentHooksSection()

            Section {
                LabeledContent("开发环境目录") {
                    Text(env.env == nil ? L("检测中…") : env.hasDevRoot ? Paths.display(env.devRoot) : L("没有设置 DEVTOOLS_HOME"))
                        .font(.geistMono(11.5)).foregroundStyle(Theme.ink3).textSelection(.enabled)
                }
                LabeledContent("下载源") {
                    LeafTabs(options: DevMirror.allCases.map { ($0, $0.title) },
                             selection: Binding(get: { env.mirror }, set: { env.mirror = $0 }))
                }
                HStack {
                    Spacer()
                    Button("打开开发环境页") { model.section = .environment }
                }
            } header: {
                Text("开发环境")
            } footer: {
                FooterNote(L("安装 Node、Go、Python、Rust 时用的下载源；国内镜像为 npmmirror、golang.google.cn、rsproxy 和 uv 的 Python 镜像。大肥鱼管家只改开发环境目录里 env.sh 中标记好的一段，写入前自动备份。"))
            }
        }
        .onAppear {
            scripts = ScriptCommands.load()
            if env.env == nil { env.scanIfNeeded() }
        }
    }

    private func pickWorktreeRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = L("选择放新 worktree 的文件夹")
        panel.directoryURL = URL(fileURLWithPath: Paths.isDirectory(model.prefs.worktreeRoot) ? model.prefs.worktreeRoot : Paths.home)
        if panel.runModal() == .OK, let url = panel.url { model.prefs.worktreeRoot = url.path }
    }

    private func openScriptsFolder() {
        let dir = ScriptCommands.directory
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            NSWorkspace.shared.open(URL(fileURLWithPath: dir))
        } catch {
            scriptError = L("无法创建文件夹：\(error.localizedDescription)")
        }
    }

    private func createExample() {
        do {
            let path = try ScriptCommands.createExample()
            scripts = ScriptCommands.load()
            scriptError = nil
            edit(path)
        } catch {
            scriptError = L("无法新建示例脚本：\(error.localizedDescription)")
        }
    }

    private func edit(_ path: String) { model.repos.edit(path) }
}

extension ScriptCommand.Mode {
    var title: String {
        switch self {
        case .silent: return L("只提示结果")
        case .output: return L("显示输出")
        case .terminal: return L("在终端里运行")
        }
    }
}

/// “终端”页的字体、字号、行高、⌥ 键（大画面和缩略图都用这套字体）
struct TerminalPageSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var prefs = model.prefs
        Section {
            Picker("字体", selection: $prefs.terminalFont) {
                Text("系统等宽字体（SF Mono）").tag("system")
                ForEach(TerminalFontChoices.families(including: prefs.terminalFont), id: \.self) { Text(verbatim: $0).tag($0) }
            }
            LabeledContent("字号") {
                HStack(spacing: 10) {
                    // 不用 step：带 step 的滑块会画一排刻度，太密；取值时自己取整
                    Slider(value: Binding(get: { model.prefs.terminalFontSize }, set: { model.prefs.terminalFontSize = $0.rounded() }),
                           in: Preferences.terminalFontSizes).frame(width: 200)
                    Text(verbatim: "\(Int(prefs.terminalFontSize)) pt").font(.geistMono(12)).foregroundStyle(Theme.ink2).frame(width: 44, alignment: .trailing)
                }
            }
            LabeledContent("行高") {
                HStack(spacing: 10) {
                    Slider(value: Binding(get: { model.prefs.terminalLineHeight }, set: { model.prefs.terminalLineHeight = ($0 * 20).rounded() / 20 }),
                           in: Preferences.terminalLineHeights).frame(width: 200)
                    Text(verbatim: String(format: "%.2f", prefs.terminalLineHeight)).font(.geistMono(12)).foregroundStyle(Theme.ink2)
                        .frame(width: 44, alignment: .trailing)
                }
            }
            Toggle("⌥ 键当 Meta 键", isOn: $prefs.terminalOptionAsMeta)
            TerminalLinesView(screen: TerminalFontChoices.preview, fontName: prefs.terminalFont, fontSize: CGFloat(prefs.terminalFontSize),
                              lineHeight: CGFloat(prefs.terminalLineHeight))
                .frame(height: min(220, CGFloat(prefs.terminalFontSize) * CGFloat(prefs.terminalLineHeight) * 1.35 * 5 + 16))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        } header: {
            Text("终端页")
        } footer: {
            FooterNote(L("大画面里也能用 ⌘= / ⌘- 调字号。框线和中文按格子画，换什么字体都对得齐；字体里没有的字（中文、emoji）用系统的替补字体。⌥ 键当 Meta 键时 ⌥B、⌥F 这些按 Esc 加字母送（按单词移动光标），关着时 ⌥ 打出来什么字就送什么字。"))
        }
    }
}

/// 能选的终端字体：这台 Mac 上装的等宽字体（第一次打开设置时找一遍，记着）
@MainActor
enum TerminalFontChoices {
    private static var cached: [String]?

    static func families(including current: String) -> [String] {
        if cached == nil {
            let fm = NSFontManager.shared
            var list = fm.availableFontFamilies.filter { family in
                guard !family.hasPrefix("."), let member = fm.availableMembers(ofFontFamily: family)?.first,
                      let name = member.first as? String, let font = NSFont(name: name, size: 12) else { return false }
                return font.isFixedPitch
            }
            if PomeloFonts.available, !list.contains("Geist Mono") { list.append("Geist Mono") }
            cached = list.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        }
        var out = cached ?? []
        if current != "system", !out.contains(current) { out.insert(current, at: 0) }
        return out
    }

    /// 预览：提示符、中文、框线（编的）
    static let preview: TerminalScreen = {
        let e = "\u{1B}["
        let text = [
            "\(e)1;38;2;183;189;248m~/code/demo-app\(e)0m \(e)32mmain\(e)0m \(e)35m❯\(e)0m git status --short",
            " \(e)33mM\(e)0m src/app.ts   \(e)90m# " + L("中文和框线都按格子对齐") + "\(e)0m",
            "\(e)38;5;209m╭──────────────╮\(e)0m \(e)7m " + L("反色") + " \(e)0m \(e)1m" + L("粗体") + "\(e)0m \(e)3mitalic\(e)0m",
            // 框里那行故意用中文：演示一个中文字占两格、右边的竖线照样对齐
            "\(e)38;5;209m│\(e)0m 中文对齐 ok  \(e)38;5;209m│\(e)0m ▁▂▃▅▆▇ ⣿⣶⣤",  // l10n:keep
            "\(e)38;5;209m╰──────────────╯\(e)0m",
        ].joined(separator: "\n")
        return TerminalScreen(lines: TerminalANSI.parse(text), width: 80, height: 5)
    }()
}
