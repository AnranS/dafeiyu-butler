import XCTest
@testable import PomeloCore

/// 终端（tmux）：SGR 解析、list-panes 的解析、控制模式的消息切分、会话名、send-keys 的参数、按键映射、
/// 钩子记下的窗格怎么对上、分组；最后几个用真的 tmux（找不到就跳过）在一个一次性的 socket 上跑，跑完关掉，不碰你自己的 tmux
final class TerminalsTests: XCTestCase {
    // MARK: - SGR

    private func lines(_ s: String) -> [TerminalLine] { TerminalANSI.parse(s) }

    func testPlainTextAndBasicColors() {
        let l = lines("hi \u{1B}[31mred\u{1B}[0m ok\n\u{1B}[1;42mbold on green\u{1B}[m")
        XCTAssertEqual(l.count, 2)
        XCTAssertEqual(l[0].text, "hi red ok")
        XCTAssertEqual(l[0].runs.map(\.text), ["hi ", "red", " ok"])
        XCTAssertEqual(l[0].runs[1].style.fg, .indexed(1))
        XCTAssertEqual(l[0].runs[2].style, .plain)
        XCTAssertEqual(l[1].runs[0].style, TerminalStyle(bg: .indexed(2), bold: true))
    }

    func testBrightAnd256AndTruecolor() {
        let l = lines("\u{1B}[91ma\u{1B}[104mb\u{1B}[38;5;208mc\u{1B}[48;5;17md\u{1B}[38;2;10;20;30me\u{1B}[48:2::1:2:3mf\u{1B}[38:5:99mg\u{1B}[38:2:4:5:6mh")
        let runs = l[0].runs
        XCTAssertEqual(runs.map(\.text), ["a", "b", "c", "d", "e", "f", "g", "h"])
        XCTAssertEqual(runs[0].style.fg, .indexed(9))
        XCTAssertEqual(runs[1].style.bg, .indexed(12))
        XCTAssertEqual(runs[2].style.fg, .indexed(208))
        XCTAssertEqual(runs[3].style.bg, .indexed(17))
        XCTAssertEqual(runs[4].style.fg, .rgb(10, 20, 30))
        XCTAssertEqual(runs[5].style.bg, .rgb(1, 2, 3), "冒号写法带色彩空间")
        XCTAssertEqual(runs[6].style.fg, .indexed(99))
        XCTAssertEqual(runs[7].style.fg, .rgb(4, 5, 6), "冒号写法不带色彩空间")
        XCTAssertEqual(runs[7].style.bg, .rgb(1, 2, 3), "前面的背景色还在")
    }

    func testAttributesAndPartialResets() {
        var s = TerminalStyle.plain
        TerminalANSI.applySGR("1;2;3;4;7;9;31;44", to: &s)
        XCTAssertEqual(s, TerminalStyle(fg: .indexed(1), bg: .indexed(4), bold: true, dim: true, italic: true, underline: true,
                                        inverse: true, strikethrough: true))
        TerminalANSI.applySGR("22;23;24;27;29", to: &s)
        XCTAssertEqual(s, TerminalStyle(fg: .indexed(1), bg: .indexed(4)))
        TerminalANSI.applySGR("39", to: &s)
        XCTAssertNil(s.fg)
        XCTAssertEqual(s.bg, .indexed(4))
        TerminalANSI.applySGR("49", to: &s)
        XCTAssertEqual(s, .plain)
        TerminalANSI.applySGR("4:3", to: &s)
        XCTAssertTrue(s.underline, "4:3 是波浪下划线")
        TerminalANSI.applySGR("4:0", to: &s)
        XCTAssertFalse(s.underline)
        TerminalANSI.applySGR("31", to: &s)
        TerminalANSI.applySGR("", to: &s)
        XCTAssertEqual(s, .plain, "ESC[m 等于 ESC[0m")
        TerminalANSI.applySGR("58;2;1;2;3;1", to: &s)
        XCTAssertEqual(s, TerminalStyle(bold: true), "下划线颜色的参数被吃掉，后面的 1 照样生效")
        TerminalANSI.applySGR("38;5", to: &s)
        XCTAssertEqual(s, TerminalStyle(bold: true), "截断的扩展颜色不改颜色")
        TerminalANSI.applySGR("38;2;300;-1;5", to: &s)
        XCTAssertEqual(s.fg, .rgb(255, 0, 5), "超出范围的分量夹到 0–255")
    }

    func testStyleCarriesAcrossLinesAndOtherEscapesAreSkipped() {
        let text = "\u{1B}]0;title\u{07}\u{1B}[32mgreen\nstill green\u{1B}[0m\n\u{1B}[?25lhidden cursor\u{1B}[2J\u{1B}(Bx\u{1B}]8;;https://e.x\u{1B}\\link\u{1B}]8;;\u{1B}\\\n"
        let l = lines(text)
        XCTAssertEqual(l.map(\.text), ["green", "still green", "hidden cursorxlink"])
        XCTAssertEqual(l[1].runs.first?.style.fg, .indexed(2), "样式跨行保留（capture-pane 只在变化时才写转义）")
        XCTAssertEqual(l[2].runs.first?.style, .plain)
    }

    func testPrivateSGRAndPartialSequencesAreIgnored() {
        let l = lines("a\u{1B}[>4;1mb\u{1B}[31")
        XCTAssertEqual(l.count, 1)
        XCTAssertEqual(l[0].text, "ab")
        XCTAssertEqual(l[0].runs.map(\.style), [.plain], "ESC[>4;1m 不是 SGR；最后半截的转义丢掉")
        XCTAssertEqual(lines("x\u{1B}").map(\.text), ["x"])
        XCTAssertEqual(lines("x\u{1B}]0;unterminated").map(\.text), ["x"])
    }

    func testTabsControlCharsAndWideText() {
        let l = lines("a\tb\r\u{07}\n中文\u{1B}[7m字\n")
        XCTAssertEqual(l[0].text, "a       b", "制表位 8 列；\\r 和响铃不显示")
        XCTAssertEqual(l[1].runs.map(\.text), ["中文", "字"])
        XCTAssertTrue(l[1].runs[1].style.inverse)
        XCTAssertEqual(lines("\n\n").count, 2, "空行也算")
    }

    func testCellWidthsMatchTmux() {
        func w(_ s: String) -> Int { TerminalWidth.of(s.unicodeScalars.first!) }
        XCTAssertEqual(w("a"), 1)
        XCTAssertEqual(w("中"), 2)
        XCTAssertEqual(w("。"), 2, "全角标点")
        XCTAssertEqual(w("Ａ"), 2, "全角字母")
        XCTAssertEqual(w("한"), 2)
        XCTAssertEqual(w("😀"), 2)
        XCTAssertEqual(w("─"), 1, "框线：宽度不确定的按 1 列（tmux 默认）")
        XCTAssertEqual(w("…"), 1)
        XCTAssertEqual(w("⏺"), 1, "Claude Code 的圆点是 1 列")
        XCTAssertEqual(w("\u{301}"), 0, "组合符号")
        XCTAssertEqual(w("\u{200D}"), 0, "零宽连接符")
        XCTAssertEqual(w("\u{FE0F}"), 0, "变体选择符")
        XCTAssertEqual(TerminalWidth.of("a中b😀c"), 7)
    }

    func testCellsLayoutWideAndCombining() {
        let line = lines("a中b\u{1B}[31m😀\u{1B}[0mc e\u{301}")[0]
        let cells = line.cells
        XCTAssertEqual(cells.map(\.column), [0, 1, 3, 4, 6, 7, 8])
        XCTAssertEqual(cells.map(\.width), [1, 2, 1, 2, 1, 1, 1])
        XCTAssertEqual(cells[3].style.fg, .indexed(1))
        XCTAssertEqual(cells[6].text, "e\u{301}", "组合符号叠在前一个字上")
        XCTAssertNil(cells[6].scalar)
        XCTAssertEqual(line.columns, 9)
        XCTAssertEqual(line.text(columns: 1..<3), "中")
        XCTAssertEqual(line.text(columns: 2..<4), "中b", "宽字只选到一半也算")
        XCTAssertEqual(lines("ab   ")[0].usedColumns, 2)
        XCTAssertEqual(lines("中\u{1B}[41m  \u{1B}[0m  ")[0].usedColumns, 4, "有底色的空格算")
        XCTAssertEqual(lines("中\tx")[0].cells.last?.column, 8, "制表位按列算（中文占两列）")
    }

    func testColorTable() {
        let palette = (0..<16).map { _ in (UInt8(1), UInt8(2), UInt8(3)) }
        XCTAssertTrue(TerminalColor.indexed(5).rgb(palette16: palette) == (1, 2, 3))
        XCTAssertTrue(TerminalColor.indexed(16).rgb(palette16: palette) == (0, 0, 0))
        XCTAssertTrue(TerminalColor.indexed(231).rgb(palette16: palette) == (255, 255, 255))
        XCTAssertTrue(TerminalColor.indexed(196).rgb(palette16: palette) == (255, 0, 0))
        XCTAssertTrue(TerminalColor.indexed(232).rgb(palette16: palette) == (8, 8, 8))
        XCTAssertTrue(TerminalColor.indexed(255).rgb(palette16: palette) == (238, 238, 238))
    }

    func testTrimmedBottomKeepsCursorLine() {
        var s = TerminalScreen(lines: lines("$ ls\nfile\n\n\n\n"), width: 10, height: 5)
        XCTAssertEqual(s.trimmedBottom.count, 2)
        s.cursorY = 3
        XCTAssertEqual(s.trimmedBottom.count, 4, "光标所在的行不剪掉")
    }

    // MARK: - list-panes

    private let sep = "\u{1F}"

    private func paneLine(_ fields: [String]) -> String { fields.joined(separator: sep) }

    func testParsePanesWithOptionsAndOddTitles() {
        let a = paneLine(["dfy-demo", "$1", "@3", "1", "zsh", "%7", "1", "4242", "0", "", "140", "42", "1800000000", "1", "", "/code/demo",
                          "mac", "zsh", "/code/demo/src", "mac"])
        let b = paneLine(["dfy-demo", "$1", "@4", "2", "build", "%8", "1", "4300", "1", "2", "100", "30", "0", "0", "claude", "/code/demo",
                          "mac", "node", "/code/demo", "✳ Fix", "login\(sep)tail"])
        let panes = Tmux.parsePanes([a, "garbage line", b, ""].joined(separator: "\n"))
        XCTAssertEqual(panes.count, 2)
        let p = panes[0]
        XCTAssertEqual(p.paneID, "%7")
        XCTAssertEqual(p.sessionID, "$1")
        XCTAssertEqual(p.windowID, "@3")
        XCTAssertEqual(p.path, "/code/demo/src")
        XCTAssertEqual(p.command, "zsh")
        XCTAssertEqual(p.pid, 4242)
        XCTAssertEqual(p.workspace, "/code/demo")
        XCTAssertNil(p.agent)
        XCTAssertFalse(p.dead)
        XCTAssertEqual(p.activity, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertTrue(p.isIdleShell)
        XCTAssertEqual(p.displayTitle, "zsh", "标题是主机名（tmux 的默认）时不用")
        let q = panes[1]
        XCTAssertTrue(q.dead)
        XCTAssertEqual(q.deadStatus, 2)
        XCTAssertNil(q.activity)
        XCTAssertTrue(q.userNamed)
        XCTAssertEqual(q.agent, "claude")
        XCTAssertEqual(q.title, "✳ Fix\(sep)login\(sep)tail", "标题里有分隔符也不会错位")
        XCTAssertEqual(q.displayTitle, "build", "改过名的窗口用窗口名")
    }

    func testDisplayTitleFallbacks() {
        var p = TmuxPane(session: "s", paneID: "%1", path: "/x", command: "node", title: "mac.local", host: "mac")
        XCTAssertEqual(p.displayTitle, "node")
        p.agent = "claude"
        XCTAssertEqual(p.displayTitle, "Claude Code")
        p.title = "✳ Refactor parser"
        XCTAssertEqual(p.displayTitle, "✳ Refactor parser")
        p.title = ""
        p.command = "zsh"
        XCTAssertEqual(p.displayTitle, "zsh", "智能体退出回到 shell 后不再写智能体的名字")
    }

    func testParseSessionsAndCursor() {
        let s = Tmux.parseSessions("dfy-a\(sep)$0\(sep)/code/a\nother\(sep)$1\(sep)\n")
        XCTAssertEqual(s, [TmuxSession(name: "dfy-a", id: "$0", workspace: "/code/a"), TmuxSession(name: "other", id: "$1", workspace: nil)])
        let c = Tmux.parseCursor("4 6 1 100 30 1 250 0")
        XCTAssertEqual(c?.x, 4)
        XCTAssertEqual(c?.y, 6)
        XCTAssertEqual(c?.visible, true)
        XCTAssertEqual(c?.width, 100)
        XCTAssertEqual(c?.height, 30)
        XCTAssertEqual(c?.alternate, true)
        XCTAssertEqual(c?.history, 250)
        XCTAssertNil(Tmux.parseCursor("x y"))
    }

    // MARK: - 控制模式

    func testControlParserNotificationsAndFraming() {
        var p = TmuxControlParser()
        var events = p.feed(Data("%begin 1700 286 0\n%end 1700 286 0\n%session-changed $0 one\n%output %0 e\\010ch".utf8))
        XCTAssertEqual(events, [.reply(ok: true, lines: [], ours: false)], "attach 自己的那一对，flags 是 0")
        events = p.feed(Data("o\n%output %12 \\033[1m\n%window-add @3\n%unlinked-window-close @2\n%pane-mode-changed %5\n".utf8))
        XCTAssertEqual(events, [.output(pane: "%0"), .output(pane: "%12"), .structure, .structure, .paneChanged(pane: "%5")])
        // 回复：一行被切成两半；中间有一行看着像 %end 但编号不对，不算结束
        events = p.feed(Data("%begin 1701 290 1\nline one\n%end 1701 999 1\n\u{1B}[31mred\u{1B}[0m\n%en".utf8))
        XCTAssertEqual(events, [])
        events = p.feed(Data("d 1701 290 1\n%begin 1702 291 1\nparse error: unknown command: x\n%error 1702 291 1\n%exit\n".utf8))
        XCTAssertEqual(events, [.reply(ok: true, lines: ["line one", "%end 1701 999 1", "\u{1B}[31mred\u{1B}[0m"], ours: true),
                                .reply(ok: false, lines: ["parse error: unknown command: x"], ours: true),
                                .exit(reason: nil)])
        XCTAssertEqual(p.feed(Data("%exit server exited\r\n%output bogus\n%sessions-changed\n".utf8)),
                       [.exit(reason: "server exited"), .structure], "不是窗格 id 的 %output 不认")
    }

    func testControlAttachArguments() {
        XCTAssertEqual(TmuxControlClient.attachArguments(session: "$3"), ["-C", "attach-session", "-f", "ignore-size", "-t", "$3"])
        XCTAssertEqual(TmuxControlClient.attachArguments(session: "dfy-a"), ["-C", "attach-session", "-f", "ignore-size", "-t", "=dfy-a"])
        XCTAssertEqual(Tmux.captureCommand(pane: "%5"), "capture-pane -p -e -N -t %5")
        XCTAssertEqual(Tmux.captureCommand(pane: "%5", history: 2000), "capture-pane -p -e -N -t %5 -S -2000")
        XCTAssertNil(Tmux.captureCommand(pane: "%5; kill-server"), "只接受 %数字")
        XCTAssertNil(Tmux.cursorCommand(pane: "x"))
    }

    // MARK: - 名字、参数

    func testSessionNames() {
        XCTAssertEqual(Tmux.sessionName(repo: "Demo.App", checkout: nil, directory: "/code/Demo.App", taken: []), "dfy-demo-app")
        XCTAssertEqual(Tmux.sessionName(repo: "demo", checkout: "fix/login timeout", directory: "/wt/demo/fix", taken: []), "dfy-demo-fix-login-timeout")
        XCTAssertEqual(Tmux.sessionName(repo: "demo", checkout: "demo", directory: "/code/demo", taken: []), "dfy-demo", "仓库本身不重复写名字")
        XCTAssertEqual(Tmux.sessionName(repo: nil, checkout: nil, directory: "/tmp/scratch", taken: ["dfy-scratch", "dfy-scratch-2"]), "dfy-scratch-3")
        XCTAssertEqual(Tmux.sessionName(repo: nil, checkout: nil, directory: Paths.home, taken: []), "dfy-home")
        XCTAssertEqual(Tmux.sessionName(repo: "中文项目", checkout: nil, directory: "/x/中文项目", taken: []), "dfy-term")
        XCTAssertEqual(Tmux.sessionSafe("a.b:c d"), "a-b-c-d")
        XCTAssertEqual(Tmux.cleanName("  tab\tname\u{1B}  "), "tabname")
    }

    func testArgumentsAreArgvWithEscapedSemicolons() {
        let server = TmuxServer(tmux: "/usr/bin/false", socketName: "dfy-x", configFile: "/c.conf", environment: [:])
        XCTAssertEqual(server.arguments(Tmux.sendKeysArguments(pane: "%3", input: .literal("-rf ; ls;"))),
                       ["-L", "dfy-x", "-f", "/c.conf", "-u", "send-keys", "-t", "%3", "-l", "--", "-rf ; ls\\;"],
                       "tmux 把以 ; 结尾的参数当成命令分隔：转义成 \\;；以 - 开头的字放在 -- 后面")
        XCTAssertEqual(Tmux.sendKeysArguments(pane: "%3", input: .key("C-c")), ["send-keys", "-t", "%3", "--", "C-c"])
        XCTAssertEqual(Tmux.escapeTrailingSemicolon("a\\;"), "a\\\\;")
        XCTAssertEqual(Tmux.newSessionArguments(name: "dfy.a", directory: "/d", command: ["/s.command"]),
                       ["new-session", "-d", "-P", "-F", "#{pane_id}", "-s", "dfy-a", "-c", "/d", "-x", "140", "-y", "42", "--", "/s.command"])
        XCTAssertEqual(Tmux.newWindowArguments(session: "dfy-a", directory: "/d", name: "x\ny"),
                       ["new-window", "-d", "-P", "-F", "#{pane_id}", "-t", "=dfy-a:", "-c", "/d", "-n", "xy"])
        XCTAssertEqual(server.environment["LANG"], "en_US.UTF-8")
        XCTAssertNil(TmuxServer(tmux: "/x", environment: ["TMUX": "/tmp/s,1,0", "TMUX_PANE": "%1", "LANG": "zh_CN.UTF-8"]).environment["TMUX"],
                     "不能让 tmux 以为自己在别的 tmux 里面")
    }

    func testControlModeCommandsQuoteEverything() {
        XCTAssertEqual(Tmux.quoted("it's $HOME ~ \\ \"q\" ; #{x}\n\u{1}\u{1B}é中"),
                       "\"it's \\$HOME \\~ \\\\ \\\"q\\\" ; #{x}\\n\\001\\eé中\"")
        XCTAssertEqual(Tmux.sendCommand(pane: "%3", input: .literal("-rf ;")), "send-keys -t %3 -l -- \"-rf ;\"")
        XCTAssertEqual(Tmux.sendCommand(pane: "%3", input: .key("M-Enter")), "send-keys -t %3 -- \"M-Enter\"")
        XCTAssertNil(Tmux.sendCommand(pane: "%3", input: .literal("")))
        XCTAssertNil(Tmux.sendCommand(pane: "%3; kill-server", input: .key("Enter")), "只接受 %数字")
        XCTAssertEqual(Tmux.sendBytesCommand(pane: "%3", bytes: [0x1B, 0x5B, 0x41]), "send-keys -t %3 -H 1b 5b 41")
        XCTAssertEqual(Tmux.pasteCommands(pane: "%3", buffer: "dfy-paste-1", text: "a\nb"),
                       ["set-buffer -b \"dfy-paste-1\" -- \"a\\nb\"", "paste-buffer -p -d -b \"dfy-paste-1\" -t %3"])
        XCTAssertEqual(Tmux.resizeWindowArguments(window: "@2", cols: 90, rows: 30), ["resize-window", "-t", "@2", "-x", "90", "-y", "30"])
        XCTAssertNil(Tmux.resizeWindowArguments(window: "x", cols: 90, rows: 30))
        XCTAssertEqual(Tmux.followClientSizeArguments(window: "@2"), ["set-option", "-w", "-u", "-t", "@2", "window-size"])
        XCTAssertEqual(Tmux.captureCommand(pane: "%3", start: -200, end: -1), "capture-pane -p -e -N -t %3 -S -200 -E -1")
        XCTAssertEqual(Tmux.historySizeCommand(pane: "%3"), "display-message -p -t %3 '#{history_size} #{pane_width}'")
        XCTAssertEqual(Tmux.wheelBytes(up: true, x: 2, y: 4, sgr: true), Array("\u{1B}[<64;3;5M".utf8))
        XCTAssertEqual(Tmux.wheelBytes(up: false, x: 0, y: 0, sgr: false), [0x1B, 0x5B, 0x4D, 32 + 65, 33, 33])
    }

    func testParseExtendedPaneState() {
        let c = Tmux.parseCursor("4 6 1 100 30 0 250 0 50000 1 1 201 30")
        XCTAssertEqual(c?.historyLimit, 50000)
        XCTAssertEqual(c?.mouse, true)
        XCTAssertEqual(c?.mouseSGR, true)
        XCTAssertEqual(c?.windowWidth, 201)
        XCTAssertEqual(c?.windowHeight, 30)
        let old = Tmux.parseCursor("4 6 1 100 30 0 250 0")
        XCTAssertEqual(old?.windowWidth, 100, "老的 tmux 没有这几项：窗口就当成和窗格一样大")
        XCTAssertEqual(old?.mouse, false)
    }

    func testLineInputsSplitControlCharacters() {
        XCTAssertEqual(Tmux.lineInputs("echo hi"), [.literal("echo hi"), .key("Enter")])
        XCTAssertEqual(Tmux.lineInputs("a\nb\u{1B}[31m\u{7}"), [.literal("a"), .key("Enter"), .literal("b[31m"), .key("Enter")])
        XCTAssertEqual(Tmux.lineInputs("", enter: true), [.key("Enter")])
        XCTAssertEqual(Tmux.lineInputs("x", enter: false), [.literal("x")])
    }

    func testKeyMapping() {
        func key(_ code: UInt16, _ chars: String? = nil, ctrl: Bool = false, opt: Bool = false, shift: Bool = false, cmd: Bool = false) -> TmuxInput? {
            TerminalKeys.input(keyCode: code, characters: chars, charactersIgnoringModifiers: chars?.lowercased(), control: ctrl,
                               option: opt, shift: shift, command: cmd)
        }
        XCTAssertEqual(key(36, "\r"), .key("Enter"))
        XCTAssertEqual(key(53, "\u{1B}"), .key("Escape"))
        XCTAssertEqual(key(51, "\u{7F}"), .key("BSpace"))
        XCTAssertEqual(key(48, "\t", shift: true), .key("BTab"))
        XCTAssertEqual(key(126, "\u{F700}"), .key("Up"))
        XCTAssertEqual(key(123, "\u{F702}", ctrl: true, shift: true), .key("C-S-Left"))
        XCTAssertEqual(TerminalKeys.input(keyCode: 8, characters: "\u{3}", charactersIgnoringModifiers: "c", control: true, option: false, shift: false, command: false), .key("C-c"))
        XCTAssertEqual(TerminalKeys.input(keyCode: 49, characters: " ", charactersIgnoringModifiers: " ", control: true, option: false, shift: false, command: false), .key("C-Space"))
        XCTAssertEqual(key(0, "a"), .literal("a"))
        XCTAssertEqual(key(0, "å", opt: true), .literal("å"), "⌥ 打出来的字符照样送")
        XCTAssertNil(key(0, "a", cmd: true), "⌘ 留给 App 的快捷键")
        XCTAssertEqual(key(122, "\u{F704}"), .key("F1"))
        XCTAssertEqual(key(36, "\r", shift: true), .key("Enter"), "shell 里 ⇧回车就是回车")
        XCTAssertEqual(TerminalKeys.input(keyCode: 36, characters: "\r", charactersIgnoringModifiers: "\r", control: false, option: false, shift: true,
                                          command: false, shiftEnterNewline: true), .key("M-Enter"), "智能体里 ⇧回车 = 换行不发送")
        XCTAssertEqual(key(36, "\r", opt: true), .key("M-Enter"))
        XCTAssertEqual(TerminalKeys.input(keyCode: 11, characters: "∫", charactersIgnoringModifiers: "b", control: false, option: true, shift: false,
                                          command: false, optionAsMeta: true), .key("M-b"))
        XCTAssertEqual(key(11, "∫", opt: true), .literal("∫"))
        XCTAssertTrue(TerminalKeys.isSpecial(keyCode: 126, control: false))
        XCTAssertTrue(TerminalKeys.isSpecial(keyCode: 0, control: true))
        XCTAssertFalse(TerminalKeys.isSpecial(keyCode: 0, control: false), "普通的字交给输入法")
        XCTAssertNil(key(200, "\u{F710}"), "功能键的私有字符不送")
    }

    func testConfigAndTerminfoFallback() throws {
        let text = Tmux.configText(defaultTerminal: "screen-256color")
        for line in ["set -g history-limit 50000", "set -g mouse on", "set -g default-terminal \"screen-256color\"", "set -g allow-rename off"] {
            XCTAssertTrue(text.contains(line), line)
        }
        let dir = NSTemporaryDirectory() + "dfy-terminfo-\(UUID().uuidString.prefix(8))"
        defer { try? FileManager.default.removeItem(atPath: dir) }
        XCTAssertEqual(Tmux.defaultTerminal(terminfoDirectories: [dir]), "screen-256color")
        try FileManager.default.createDirectory(atPath: Paths.join(dir, "74"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: Paths.join(dir, "74/tmux-256color"), contents: Data())
        XCTAssertEqual(Tmux.defaultTerminal(terminfoDirectories: [dir]), "tmux-256color")
        let conf = Paths.join(dir, "sub/tmux.conf")
        try Tmux.writeConfig(to: conf, defaultTerminal: "tmux-256color")
        let before = try FileManager.default.attributesOfItem(atPath: conf)[.modificationDate] as? Date
        try Tmux.writeConfig(to: conf, defaultTerminal: "tmux-256color")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: conf)[.modificationDate] as? Date, before, "内容一样时不重写")
    }

    func testAttachCommandQuotesEverything() {
        XCTAssertEqual(Tmux.attachCommand(tmux: "/opt/homebrew/bin/tmux", socketPath: "/private/tmp/tmux-501/dafeiyu", socketName: "dafeiyu", session: "dfy-a"),
                       "exec '/opt/homebrew/bin/tmux' -S '/private/tmp/tmux-501/dafeiyu' attach -t '=dfy-a'")
        XCTAssertEqual(Tmux.attachCommand(tmux: "/t", socketPath: nil, socketName: "dafeiyu", session: "x'y"),
                       "exec '/t' -L 'dafeiyu' attach -t '=x'\\''y'")
        XCTAssertEqual(TerminalLaunch.agentCommand(executable: "/bin/my claude", shell: "/bin/zsh"),
                       ["/bin/zsh", "-l", "-c", "'/bin/my claude'; exec '/bin/zsh' -l"])
    }

    // MARK: - 钩子记下的窗格

    func testSocketFromTMUXAndOurSocket() {
        XCTAssertEqual(Tmux.socketPath(fromTMUX: "/private/tmp/tmux-501/dafeiyu,4242,3"), "/private/tmp/tmux-501/dafeiyu")
        XCTAssertNil(Tmux.socketPath(fromTMUX: nil))
        XCTAssertNil(Tmux.socketPath(fromTMUX: "garbage"))
        XCTAssertTrue(Tmux.isOurSocket("/private/tmp/tmux-501/dafeiyu"))
        XCTAssertFalse(Tmux.isOurSocket("/private/tmp/tmux-501/default"), "你自己的 tmux 不算")
        XCTAssertFalse(Tmux.isOurSocket("/x/dafeiyu", knownPath: "/private/tmp/tmux-501/dafeiyu"), "知道路径时比路径")
        XCTAssertTrue(Tmux.isOurSocket("/private/tmp/tmux-501/dafeiyu", knownPath: "/private/tmp/tmux-501/dafeiyu"))
    }

    func testHookEventKeepsPaneAndOldLinesStillDecode() throws {
        let old = #"{"t":1000,"a":"claude","s":"x","e":"Stop","cwd":"/w"}"#
        let decoded = AgentEventSpool.decodeLines(Data((old + "\n").utf8)).events
        XCTAssertEqual(decoded.count, 1)
        XCTAssertNil(decoded[0].tmuxPane)
        var e = AgentEvent(time: 1001, agent: .claude, session: "x", event: "UserPromptSubmit", tmuxPane: "%4", tmuxSocket: "/tmp/tmux-501/dafeiyu")
        let line = try XCTUnwrap(AgentEventSpool.encode(e))
        let text = String(decoding: line, as: UTF8.self)
        XCTAssertTrue(text.contains(#""xp":"%4""#) && text.contains(#""xs":"/tmp/tmux-501/dafeiyu""#), text)
        XCTAssertEqual(AgentEventSpool.decodeLines(line).events.first, e)
        var table = AgentSessionTable()
        table.apply(decoded[0])
        table.apply(e)
        e.tmuxPane = nil
        e.event = "Stop"
        e.time = 1002
        let s = table.apply(e).new
        XCTAssertEqual(s.tmuxPane, "%4", "后面的事件没带窗格时，记着的不丢")
        XCTAssertEqual(s.tmuxSocket, "/tmp/tmux-501/dafeiyu")
    }

    func testAgentPaneMatching() {
        let panes = [TmuxPane(session: "dfy-a", paneID: "%1", path: "/a", command: "claude", pid: 100),
                     TmuxPane(session: "dfy-a", paneID: "%2", path: "/a", command: "zsh", pid: 200)]
        func session(_ id: String, pane: String?, socket: String? = "/private/tmp/tmux-501/dafeiyu", pid: Int32? = nil,
                     status: String = "UserPromptSubmit", at t: Double = 10) -> AgentSession {
            var table = AgentSessionTable()
            return table.apply(AgentEvent(time: t, agent: .claude, session: id, event: status, pid: pid, tmuxPane: pane, tmuxSocket: socket)).new
        }
        let tree: [Int32: Int32] = [150: 100, 160: 150, 250: 200]
        func isDescendant(_ pid: Int32, _ ancestor: Int32) -> Bool {
            var p = pid
            while true {
                if p == ancestor { return true }
                guard let parent = tree[p] else { return false }
                p = parent
            }
        }
        let sessions = [
            session("a", pane: "%1", pid: 160),
            session("old", pane: "%1", pid: 160, at: 5),
            session("wrong-pid", pane: "%2", pid: 160),
            session("other-server", pane: "%2", socket: "/private/tmp/tmux-501/default"),
            session("no-pane", pane: nil),
            session("ended", pane: "%2", status: "SessionEnd"),
            session("gone-pane", pane: "%9"),
        ]
        let m = TerminalAgentMatch.match(panes: panes, sessions: sessions, socketPath: nil, isDescendant: isDescendant)
        XCTAssertEqual(m.keys.sorted(), ["%1"])
        XCTAssertEqual(m["%1"]?.sessionID, "a", "同一个窗格取最新的会话")
        let ok = TerminalAgentMatch.match(panes: panes, sessions: [session("b", pane: "%2", pid: 250)], socketPath: nil, isDescendant: isDescendant)
        XCTAssertEqual(ok["%2"]?.sessionID, "b")
        XCTAssertTrue(TerminalAgentMatch.processIsDescendant(getpid(), getppid()))
        XCTAssertTrue(TerminalAgentMatch.processIsDescendant(getpid(), getpid()))
        XCTAssertFalse(TerminalAgentMatch.processIsDescendant(getppid(), getpid()))
    }

    // MARK: - 分组

    func testGroupingByProjectAndWorktree() {
        func pane(_ id: String, session: String, sid: String, window: Int = 1, path: String, workspace: String? = nil) -> TmuxPane {
            var p = TmuxPane(session: session, sessionID: sid, windowIndex: window, paneID: id, path: path, command: "zsh")
            p.workspace = workspace
            return p
        }
        let panes = [
            pane("%5", session: "dfy-demo-fix", sid: "$2", path: "/wt/demo/fix/src", workspace: "/wt/demo/fix"),
            pane("%1", session: "dfy-demo", sid: "$0", path: "/elsewhere", workspace: "/code/demo"),
            pane("%2", session: "dfy-demo", sid: "$0", window: 2, path: "/code/demo/lib"),
            pane("%3", session: "scratch", sid: "$1", path: "/tmp/scratch"),
            pane("%4", session: "api", sid: "$3", path: "/code/api/cmd"),
        ]
        let checkouts: [String: TerminalCheckout] = [
            "/code/demo": TerminalCheckout(path: "/code/demo", mainRepo: "/code/demo", branch: "main"),
            "/wt/demo/fix": TerminalCheckout(path: "/wt/demo/fix", mainRepo: "/code/demo", branch: "fix-login"),
            "/code/api/cmd": TerminalCheckout(path: "/code/api", mainRepo: "/code/api", branch: nil),
        ]
        var lookups: [String] = []
        let groups = TerminalWorkspaces.group(panes: panes, checkout: { dir in lookups.append(dir); return checkouts[dir] },
                                              repoNames: ["/code/demo": "Demo"])
        XCTAssertEqual(groups.map(\.name), ["api", "Demo", "其他"])
        XCTAssertEqual(groups[1].workspaces.map(\.title), ["main", "fix-login"], "仓库本身在前")
        XCTAssertEqual(groups[1].workspaces[0].panes, ["%1", "%2"], "会话的窗格都归在会话的文件夹下，不管各自 cd 到哪")
        XCTAssertTrue(groups[1].workspaces[1].isWorktree)
        XCTAssertEqual(groups[0].workspaces.first?.path, "/code/api")
        XCTAssertEqual(groups[0].workspaces.first?.title, "api")
        XCTAssertTrue(groups[2].isOther)
        XCTAssertEqual(groups[2].workspaces.first?.title, "scratch")
        XCTAssertEqual(groups.map(\.paneCount), [1, 3, 1])
        XCTAssertEqual(lookups.count, Set(lookups).count, "每个文件夹只查一次")
    }

    func testCheckoutOnDisk() throws {
        let root = (Paths.realpath(NSTemporaryDirectory()) ?? NSTemporaryDirectory()) + "/dfy-co-\(UUID().uuidString.prefix(8))"
        defer { try? FileManager.default.removeItem(atPath: root) }
        let fm = FileManager.default
        try fm.createDirectory(atPath: Paths.join(root, "repo/.git/worktrees/wt"), withIntermediateDirectories: true)
        try "ref: refs/heads/main\n".write(toFile: Paths.join(root, "repo/.git/HEAD"), atomically: true, encoding: .utf8)
        try fm.createDirectory(atPath: Paths.join(root, "repo/src/deep"), withIntermediateDirectories: true)
        try fm.createDirectory(atPath: Paths.join(root, "wt/sub"), withIntermediateDirectories: true)
        try "gitdir: \(root)/repo/.git/worktrees/wt\n".write(toFile: Paths.join(root, "wt/.git"), atomically: true, encoding: .utf8)
        try "ref: refs/heads/fix-login\n".write(toFile: Paths.join(root, "repo/.git/worktrees/wt/HEAD"), atomically: true, encoding: .utf8)
        try "../..\n".write(toFile: Paths.join(root, "repo/.git/worktrees/wt/commondir"), atomically: true, encoding: .utf8)
        let main = TerminalWorkspaces.checkout(containing: Paths.join(root, "repo/src/deep"))
        XCTAssertEqual(main, TerminalCheckout(path: Paths.join(root, "repo"), mainRepo: Paths.join(root, "repo"), branch: "main"))
        let wt = TerminalWorkspaces.checkout(containing: Paths.join(root, "wt/sub"))
        XCTAssertEqual(wt, TerminalCheckout(path: Paths.join(root, "wt"), mainRepo: Paths.join(root, "repo"), branch: "fix-login"))
        XCTAssertNil(TerminalWorkspaces.checkout(containing: root))
    }
}

// MARK: - 真的 tmux

/// 在一次性的 socket 上起一个 tmux 服务器（socket 放在自己的临时目录里），跑完关掉、删掉。找不到 tmux 就跳过
final class TmuxIntegrationTests: XCTestCase {
    private var dir: String!
    private var server: TmuxServer!

    override func setUpWithError() throws {
        try super.setUpWithError()
        guard let tmux = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"].first(where: FileManager.default.isExecutableFile) else {
            throw XCTSkip("没有 tmux")
        }
        // socket 路径不能太长（104 字节）：放在 /tmp 下面
        dir = "/private/tmp/dfy-tt-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: Paths.join(dir, "home"), withIntermediateDirectories: true)
        let conf = try Tmux.writeConfig(to: Paths.join(dir, "tmux.conf"))
        // 窗格里用 /bin/sh、主目录是临时的：不读你自己的 shell 配置
        let env = ["PATH": "/usr/bin:/bin", "HOME": Paths.join(dir, "home"), "SHELL": "/bin/sh", "TMUX_TMPDIR": dir!, "LANG": "en_US.UTF-8", "ENV": "",
                   "HISTFILE": "/dev/null"]
        server = TmuxServer(tmux: tmux, socketName: "dfy-test-\(UUID().uuidString.prefix(8))", configFile: conf, environment: env)
    }

    override func tearDown() {
        server?.killServer()
        if let dir {
            // 等服务器和窗格里的 shell 都退出（它们退出时可能还往临时目录里写东西），再删
            for _ in 0..<40 {
                try? FileManager.default.removeItem(atPath: dir)
                if !Paths.exists(dir) { break }
                Thread.sleep(forTimeInterval: 0.05)
            }
            XCTAssertFalse(Paths.exists(dir), "临时目录要删干净")
        }
        super.tearDown()
    }

    private func waitFor(_ timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return condition()
    }

    func testSessionCaptureSendKeysAndKill() throws {
        XCTAssertEqual(server.listPanes(), [], "服务器还没起来：没有窗格，不算出错")
        let work = Paths.join(dir, "work dir")
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        let pane = try server.newSession(name: "dfy-it", directory: work, width: 90, height: 20)
        XCTAssertTrue(Tmux.isPaneID(pane))
        try server.setSessionOption("dfy-it", "@dfy_dir", work)
        try server.setPaneOption(pane, "@dfy_agent", "claude")
        let panes = try XCTUnwrap(server.listPanes())
        XCTAssertEqual(panes.count, 1)
        XCTAssertEqual(panes[0].paneID, pane)
        XCTAssertEqual(panes[0].workspace, work, "会话选项在 list-panes 里读得到")
        XCTAssertEqual(panes[0].agent, "claude", "窗格选项也是")
        XCTAssertEqual(panes[0].width, 90)
        XCTAssertEqual(server.listSessions()?.first?.workspace, work)
        let socket = try XCTUnwrap(server.socketPath())
        XCTAssertTrue(socket.hasPrefix(dir), "socket 在测试自己的目录里")

        try server.sendLine("printf 'a;b %s\\n' \"$((6*7))\" ;", to: pane)
        XCTAssertTrue(waitFor { server.capture(pane)?.contains("a;b 42") == true }, server.capture(pane) ?? "")
        try server.send(.literal("printf '\\033[31mRED\\033[0m\\n'"), to: pane)
        try server.send(.key("Enter"), to: pane)
        XCTAssertTrue(waitFor {
            TerminalANSI.parse(server.capture(pane) ?? "").contains { $0.runs.contains { $0.text == "RED" && $0.style.fg == .indexed(1) } }
        }, "capture-pane -e 带回颜色")

        let second = try server.newWindow(session: "dfy-it", directory: work, name: "logs")
        XCTAssertEqual(server.listPanes()?.count, 2)
        try server.renameWindow(try XCTUnwrap(server.listPanes()?.first { $0.paneID == second }?.windowID), to: "build;")
        XCTAssertEqual(server.listPanes()?.first { $0.paneID == second }?.windowName, "build;")
        XCTAssertEqual(server.listPanes()?.first { $0.paneID == second }?.userNamed, true)
        try server.killPane(second)
        XCTAssertEqual(server.listPanes()?.count, 1)
        XCTAssertThrowsError(try server.killPane("bogus"))
        try server.killSession("dfy-it")
        XCTAssertEqual(server.listPanes(), [])
    }

    func testControlModeLiveUpdates() throws {
        let pane = try server.newSession(name: "dfy-live", directory: dir, width: 80, height: 15)
        let panes = try XCTUnwrap(server.listPanes())
        let lock = NSLock()
        var screens: [TerminalScreen] = []
        var structureChanges = 0
        let live = TmuxLive(server: server, onScreen: { id, s in
            guard id == pane else { return }
            lock.withLock { screens.append(s) }
        }, onStructure: { lock.withLock { structureChanges += 1 } })
        live.watch(panes, focused: pane)
        XCTAssertTrue(waitFor { lock.withLock { !screens.isEmpty } }, "刚开始看就抓一次")
        XCTAssertEqual(lock.withLock { screens.last?.height }, 15)
        XCTAssertEqual(lock.withLock { screens.last?.lines.count }, 15, "不带历史时就是可见的那几行")
        XCTAssertEqual(live.clientCount(), 1)
        try server.sendLine("echo live-marker-$((40+2))", to: pane)
        XCTAssertTrue(waitFor { lock.withLock { screens.last?.text.contains("live-marker-42") == true } }, "有输出时控制模式叫醒我们再抓")
        XCTAssertNotNil(lock.withLock { screens.last?.cursorY })
        // 历史：带着前面的行一起抓
        for i in 0..<30 { try server.sendLine("echo row-\(i)", to: pane) }
        XCTAssertTrue(waitFor { lock.withLock { screens.last?.text.contains("row-29") == true } })
        live.watch(panes, focused: pane, history: 200)
        XCTAssertTrue(waitFor { lock.withLock { (screens.last?.historyLines ?? 0) > 0 && screens.last?.text.contains("row-0") == true } })
        _ = try server.newWindow(session: "dfy-live", directory: dir)
        XCTAssertTrue(waitFor { lock.withLock { structureChanges > 0 } }, "新窗口：通知重新列一遍")
        live.stop()
        XCTAssertTrue(waitFor { live.clientCount() == 0 }, "页面关了：客户端全部断开")
        XCTAssertEqual(server.listPanes()?.count, 2, "断开不影响会话")
    }

    func testTypingPasteHistoryResizeThroughControlClient() throws {
        let pane = try server.newSession(name: "dfy-type", directory: dir, width: 80, height: 15, command: ["/bin/sh"])
        let window = try XCTUnwrap(server.listPanes()?.first { $0.paneID == pane }?.windowID)
        let lock = NSLock()
        var latest: TerminalScreen?
        let live = TmuxLive(server: server, onScreen: { id, s in if id == pane { lock.withLock { latest = s } } }, onStructure: {})
        defer { live.stop() }
        live.watch(try XCTUnwrap(server.listPanes()), focused: pane)
        XCTAssertTrue(waitFor { live.clientCount() == 1 })
        func screenText() -> String { lock.withLock { latest?.text ?? "" } }
        // 打字：引号、$、~、分号、中文原样到 shell（tmux 没有改掉它们）
        let typed = "echo 'it'\\''s' \"$((6*7))\" x~y 中文 ;"
        let sent = expectation(description: "sent")
        live.send([.literal(typed), .key("Enter")], to: pane) { error in
            XCTAssertNil(error)
            sent.fulfill()
        }
        wait(for: [sent], timeout: 5)
        XCTAssertTrue(waitFor { screenText().contains("it's 42 x~y 中文") }, screenText())
        XCTAssertTrue(screenText().contains(typed), "回显的命令行和打的一样")
        // 粘贴两行：两条都执行
        live.paste("echo pasted-1\necho pasted-2\n", to: pane)
        XCTAssertTrue(waitFor { screenText().contains("\npasted-1") && screenText().contains("\npasted-2") }, screenText())
        // 历史：前后读两次历史行数，对得上才算；回来的行知道自己是第几行
        try server.sendLine("i=0; while [ $i -lt 60 ]; do echo hist-$i; i=$((i+1)); done", to: pane)
        XCTAssertTrue(waitFor { screenText().contains("hist-59") })
        let h = try XCTUnwrap(lock.withLock { latest?.historySize })
        XCTAssertGreaterThan(h, 20)
        let got = expectation(description: "history")
        let received = Locked<TmuxHistoryChunk?>(nil)
        live.history(pane: pane, start: -h, end: -h + 2) { c in
            received.withLock { $0 = c }
            got.fulfill()
        }
        wait(for: [got], timeout: 5)
        let chunk = received.value_
        XCTAssertEqual(chunk?.firstRow, 0)
        XCTAssertEqual(chunk?.lines.count, 3)
        XCTAssertEqual(chunk?.width, 80)
        XCTAssertTrue(chunk?.lines.first?.text.contains("echo 'it'") == true, chunk?.lines.first?.text ?? "nil")
        // 改窗口大小（大画面跟着页面走）
        live.resize(window: window, pane: pane, cols: 60, rows: 12)
        XCTAssertTrue(waitFor { server.listPanes()?.first { $0.paneID == pane }.map { $0.width == 60 && $0.height == 12 } == true })
        XCTAssertTrue(waitFor { lock.withLock { latest?.width == 60 && latest?.height == 12 } }, "改完大小重新抓了画面")
        // 原样的字节（鼠标滚轮）：cat -v 显示出来
        let cat = try server.newWindow(session: "dfy-type", directory: dir, command: ["/bin/cat", "-v"])
        live.watch(try XCTUnwrap(server.listPanes()), focused: cat)
        live.sendBytes(Tmux.wheelBytes(up: true, x: 0, y: 0, sgr: true) + [0x0D], to: cat)
        XCTAssertTrue(waitFor { (server.capture(cat) ?? "").contains("^[[<64;1;1M") }, server.capture(cat) ?? "")
    }

    func testListTerminalsToolAndAgentStatus() throws {
        var settings = PomeloMCPSettings(projectRoots: [])
        settings.environment = LoginEnvironment(variables: server.environment, shell: "/bin/sh", startupTime: 0)
        settings.tmuxSocket = server.socketName
        let frozen = settings
        let tool = try XCTUnwrap(PomeloMCP.tools { frozen }.first { $0.name == "list_terminals" })
        XCTAssertEqual(tool.annotations, .readOnly)
        var out = try XCTUnwrap(try tool.run(MCPArguments([:])).structured as? [String: Any])
        XCTAssertEqual(out["serverRunning"] as? Bool, false)
        XCTAssertEqual((out["terminals"] as? [Any])?.count, 0)

        let pane = try server.newSession(name: "dfy-mcp", directory: dir)
        try server.setSessionOption("dfy-mcp", "@dfy_dir", dir)
        out = try XCTUnwrap(try tool.run(MCPArguments([:])).structured as? [String: Any])
        let t = try XCTUnwrap((out["terminals"] as? [[String: Any]])?.first)
        XCTAssertEqual(t["pane"] as? String, pane)
        XCTAssertEqual(t["workspace"] as? String, dir)
        XCTAssertEqual(t["running"] as? Bool, false, "空闲的 shell")
        XCTAssertNil(t["screen"], "不给画面内容")

        // 钩子记下了这个窗格：带上智能体的状态
        let socket = try XCTUnwrap(server.socketPath())
        var table = AgentSessionTable()
        var e = AgentEvent(time: Date().timeIntervalSince1970, agent: .claude, session: "x", event: "PermissionRequest", tool: "Bash", detail: "make test")
        e.tmuxPane = pane
        e.tmuxSocket = socket
        table.apply(e)
        let env = LoginEnvironment(variables: server.environment, shell: "/bin/sh", startupTime: 0)
        let listed = TerminalList.load(environment: env, socketName: server.socketName, agents: table)
        let data = try JSONEncoder().encode(listed)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let first = try XCTUnwrap((json["terminals"] as? [[String: Any]])?.first)
        XCTAssertEqual(first["agentStatus"] as? String, "needsApproval")
        XCTAssertEqual(first["waitingFor"] as? String, "Bash：make test")
        XCTAssertEqual(json["socket"] as? String, socket)
    }

    func testAgentScriptRunsInPaneWithPromptIntact() throws {
        let fake = Paths.join(dir, "bin/fake-agent")
        try FileManager.default.createDirectory(atPath: Paths.parent(fake), withIntermediateDirectories: true)
        let out = Paths.join(dir, "args.bin")
        try "#!/bin/sh\nfor a in \"$@\"; do printf '%s\\0' \"$a\"; done > \(Shell.quote(out))\n".write(toFile: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: fake)
        let pwned = Paths.join(dir, "pwned")
        let prompt = "Fix it: $(touch \(pwned)) `touch \(pwned)` ; touch \(pwned) ;\n'quoted' \"double\" #{session_name}"
        let script = try AgentLauncher.prepare(executable: fake, workdir: dir, prompt: prompt, directory: Paths.join(dir, "agent"), keepShell: true)
        let pane = try server.newSession(name: "dfy-agent", directory: dir, command: TerminalLaunch.scriptCommand(script))
        try server.setPaneOption(pane, "remain-on-exit", "on")
        XCTAssertTrue(waitFor(10) { Paths.exists(out) })
        XCTAssertTrue(waitFor { (try? String(contentsOfFile: out, encoding: .utf8))?.hasSuffix("\0") == true })
        let args = try String(contentsOfFile: out, encoding: .utf8).split(separator: "\0", omittingEmptySubsequences: false).dropLast().map(String.init)
        XCTAssertEqual(args, ["--", prompt], "任务内容原样当一个参数传进去，tmux 和 shell 都不解释它")
        XCTAssertFalse(Paths.exists(pwned))
        XCTAssertTrue(waitFor { Paths.children(Paths.join(dir, "agent")).isEmpty }, "脚本和提示词文件用完就删")
        XCTAssertEqual(server.listPanes()?.first?.dead, false, "智能体退出后留在 shell 里")
    }
}
