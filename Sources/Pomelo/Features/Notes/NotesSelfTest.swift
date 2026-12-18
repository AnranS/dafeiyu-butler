import AppKit
import PomeloCore
import SwiftUI

/// 调试用：把编辑器里会改结构的操作（回车分块、删除合并、撤销、缩进、换种类、斜杠菜单、移动）按顺序走一遍，逐条核对。
/// 只在示例数据模式下跑（不读写磁盘）。用法：scripts/render_preview.sh <目录> zh notes-selftest
@MainActor
enum NotesSelfTest {
    static func run(_ m: NotesModel) {
        var failures: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print((ok ? "PASS " : "FAIL ") + name + (ok ? "" : "  " + detail()))  // l10n:keep 调试输出
            if !ok { failures.append(name) }
        }
        guard m.sample, m.newPage(title: "自检") != nil, m.editing != nil else {  // l10n:keep 调试数据
            print("FAIL 没建成页面")  // l10n:keep 调试输出
            return
        }
        var texts: [String] { m.editing?.blocks.map(\.text) ?? [] }
        var kinds: [NoteBlockKind] { m.editing?.blocks.map(\.kind) ?? [] }
        var indents: [Int] { m.editing?.blocks.map(\.indent) ?? [] }
        func id(_ i: Int) -> String { m.editing!.blocks[i].id }

        // 回车分块、删除键合并、撤销重做
        m.setText(id(0), "第一行")  // l10n:keep 调试数据
        m.split(id(0), at: 2)
        check("split", texts == ["第一", "行"], "\(texts)")  // l10n:keep 调试数据
        check("split focus", m.focusRequest?.block == id(1) && m.focusRequest?.location == 0)
        m.backspaceAtStart(id(1))
        check("merge", texts == ["第一行"], "\(texts)")  // l10n:keep 调试数据
        check("merge focus", m.focusRequest?.block == id(0) && m.focusRequest?.location == 2)
        m.undo()
        check("undo", texts == ["第一", "行"], "\(texts)")  // l10n:keep 调试数据
        m.redo()
        check("redo", texts == ["第一行"], "\(texts)")  // l10n:keep 调试数据

        // 光标在最前面回车：上面插一个空块
        m.split(id(0), at: 0)
        check("split at start", texts == ["", "第一行"] && m.focusRequest?.block == id(1), "\(texts)")  // l10n:keep 调试数据
        m.backspaceAtStart(id(1))
        check("merge into empty", texts == ["第一行"], "\(texts)")  // l10n:keep 调试数据

        // 列表接着是列表；空的列表项回车退出列表
        m.convert(id(0), to: .bullet)
        m.split(id(0), at: 3)
        check("bullet continues", kinds == [.bullet, .bullet], "\(kinds)")
        m.indent(id(1))
        check("indent", indents == [0, 1], "\(indents)")
        m.split(id(1), at: 0)
        check("empty nested bullet outdents", indents == [0, 0] && kinds == [.bullet, .bullet], "\(indents) \(kinds)")
        m.split(id(1), at: 0)
        check("empty bullet exits list", kinds == [.bullet, .paragraph], "\(kinds)")
        m.backspaceAtStart(id(1))
        check("backspace empty merges", texts == ["第一行"], "\(texts)")  // l10n:keep 调试数据

        // 不是正文的块，在最前面按删除：先变回正文
        m.convert(id(0), to: .heading2)
        m.backspaceAtStart(id(0))
        check("heading → paragraph", kinds == [.paragraph], "\(kinds)")

        // 换种类：提示框的图标、代码的语言不串
        m.convert(id(0), to: .callout)
        check("callout icon", m.editing!.blocks[0].extra == "💡")
        m.convert(id(0), to: .code)
        check("code has no icon", m.editing!.blocks[0].extra == "", m.editing!.blocks[0].extra)
        m.setExtra(id(0), "swift")
        m.convert(id(0), to: .callout)
        check("callout not swift", m.editing!.blocks[0].extra == "💡", m.editing!.blocks[0].extra)
        m.convert(id(0), to: .todo)
        m.toggleChecked(id(0))
        m.convert(id(0), to: .paragraph)
        check("convert clears check", m.editing!.blocks[0].checked == false && m.editing!.blocks[0].extra == "")

        // 斜杠菜单：有字的块选“分隔线”，分隔线和后面的空块插在这一块后面（不是页面里最后一条分隔线后面）
        m.insertBlock(after: id(0), text: "中间")  // l10n:keep 调试数据
        m.insertBlock(after: id(1), kind: .divider)
        m.insertBlock(after: id(2), text: "最后")  // l10n:keep 调试数据
        m.setText(id(0), "第一行 /")  // l10n:keep 调试数据
        m.slash = NotesModel.SlashState(block: id(0), anchor: 4, query: "")
        m.chooseSlash(SlashItem.all.first { $0.action == .block(.divider) })
        check("slash divider placement", kinds == [.paragraph, .divider, .paragraph, .paragraph, .divider, .paragraph]
              && texts[0] == "第一行 " && texts[3] == "中间", "\(kinds) \(texts)")  // l10n:keep 调试数据
        // 空块里选“待办”：这一块直接变
        m.setText(id(2), "/dai")
        m.slash = NotesModel.SlashState(block: id(2), anchor: 0, query: "dai")
        m.chooseSlash(SlashItem.all.first { $0.action == .block(.todo) })
        check("slash converts empty", kinds[2] == .todo && texts[2] == "", "\(kinds) \(texts)")
        m.undo()
        check("slash is one undo step", texts[2] == "/dai" && kinds[2] == .paragraph, "\(kinds) \(texts)")

        // 上下移动：只和同一级的换
        m.mutateBlocks { bs in
            bs = [NoteBlock(kind: .bullet, text: "A"), NoteBlock(kind: .bullet, text: "A1", indent: 1),
                  NoteBlock(kind: .bullet, text: "B"), NoteBlock(kind: .bullet, text: "B1", indent: 1)]
        }
        m.move(id(2), up: true)
        check("move up with children", texts == ["B", "B1", "A", "A1"], "\(texts)")
        m.move(id(1), up: true)
        check("child stays under parent", texts == ["B", "B1", "A", "A1"], "\(texts)")
        m.move(id(0), up: false)
        check("move down with children", texts == ["A", "A1", "B", "B1"], "\(texts)")
        m.move(id(3), up: false)
        check("last child can't leave", texts == ["A", "A1", "B", "B1"], "\(texts)")

        // 拖动：放到哪一块前面就和它同一级
        m.moveBlock(id(3), before: id(0))
        check("drag adopts indent", texts == ["B1", "A", "A1", "B"] && indents == [0, 0, 1, 0], "\(texts) \(indents)")

        // 缩进进收起的折叠块：展开它
        m.mutateBlocks { bs in
            bs = [NoteBlock(kind: .toggle, text: "T", collapsed: true), NoteBlock(kind: .paragraph, text: "inside", indent: 1),
                  NoteBlock(kind: .paragraph, text: "after")]
        }
        check("collapsed hides child", m.visibleBlocks.map(\.text) == ["T", "after"])
        m.indent(id(2))
        check("indent into collapsed expands", m.editing!.blocks[0].collapsed == false && m.visibleBlocks.count == 3)

        // 粘贴多行 Markdown：拆成多个块
        m.mutateBlocks { bs in bs = [NoteBlock(kind: .paragraph, text: "前后")] }  // l10n:keep 调试数据
        m.pasteBlocks("- 一\n- 二\n\n## 标题", into: id(0), at: 1)  // l10n:keep 调试数据
        check("paste splits", texts == ["前", "一", "二", "标题", "后"] && kinds == [.paragraph, .bullet, .bullet, .heading2, .paragraph],
              "\(texts) \(kinds)")  // l10n:keep 调试数据

        // 编号
        m.mutateBlocks { bs in
            bs = [NoteBlock(kind: .numbered, text: "a"), NoteBlock(kind: .numbered, text: "a1", indent: 1),
                  NoteBlock(kind: .numbered, text: "b"), NoteBlock(kind: .paragraph, text: "x"), NoteBlock(kind: .numbered, text: "c")]
        }
        check("numbering", [0, 1, 2, 4].map { m.number(of: id($0)) } == [1, 1, 2, 1])

        // 写出去再读回来一样
        let page = m.editing!
        let back = NoteMarkdown.parse(NoteMarkdown.render(page), fallbackID: page.id, fallbackTitle: "")
        check("round trip", back.blocks.count == page.blocks.count && zip(back.blocks, page.blocks).allSatisfy { $0.sameContent(as: $1) })

        print(failures.isEmpty ? "ALL PASS" : "FAILED: \(failures.joined(separator: ", "))")  // l10n:keep 调试输出
        fflush(stdout)
    }

    /// 大页面的耗时：1500 块的页面打开、每敲一个字、弹斜杠菜单、切换页面（主线程上的时间，只打印数字）
    static func bench(_ m: NotesModel, app: AppModel, window: NSWindow, log: (String) -> Void) async {
        func ms(_ body: () -> Void) -> Double {
            let t = DispatchTime.now().uptimeNanoseconds
            body()
            return Double(DispatchTime.now().uptimeNanoseconds - t) / 1_000_000
        }
        func stats(_ xs: [Double]) -> String {
            let s = xs.sorted()
            return String(format: "n=%d median %.2f ms, p90 %.2f ms, max %.2f ms", s.count, s[s.count / 2],
                          s[min(s.count - 1, Int(Double(s.count) * 0.9))], s.last ?? 0)
        }
        guard m.sample, let page = m.newPage(title: "Bench") else { return }  // l10n:keep 调试数据
        let words = "lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod tempor"  // l10n:keep 调试数据
        m.mutateBlocks(undoable: false) { bs in
            bs = (0..<1500).map { i in
                switch i % 6 {
                case 0: return NoteBlock(kind: .heading2, text: "Section \(i)")  // l10n:keep 调试数据
                case 1: return NoteBlock(kind: .bullet, text: "item **bold** and `code` \(i)", indent: i % 12 == 1 ? 1 : 0)  // l10n:keep 调试数据
                case 2: return NoteBlock(kind: .todo, text: "task \(i) [link](https://example.com)", checked: i % 4 == 0)  // l10n:keep 调试数据
                case 3: return NoteBlock(kind: .numbered, text: "step \(i)")  // l10n:keep 调试数据
                default: return NoteBlock(kind: .paragraph, text: String(repeating: words + " ", count: 1 + i % 4))
                }
            }
        }
        m.flush()
        m.selection = "inbox"
        window.setContentSize(NSSize(width: 1240, height: 900))
        let host = NSHostingView(rootView: RootView().environment(app).frame(width: 1240, height: 900))
        window.contentView = host
        window.orderFrontRegardless()
        // 跑一圈（SwiftUI 处理改动）+ 排版；draw 时再把整个窗口画进位图（离屏整窗截图本身就要几百毫秒，只用来对照）
        func settle(draw: Bool = false) {
            RunLoop.current.run(mode: .default, before: Date())
            host.layoutSubtreeIfNeeded()
            if draw, let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) { host.cacheDisplay(in: host.bounds, to: rep) }
        }
        settle()
        log(String(format: "open 1500-block page: %.1f ms", ms { m.selection = page.id; settle() }))
        try? await Task.sleep(for: .milliseconds(500))

        // 基准：什么都不改，只跑一圈 + 重画（大页面、小页面）
        var idle: [Double] = []
        for _ in 0..<5 { idle.append(ms { settle(draw: true) }) }
        log("baseline full-window offscreen draw (not editor cost): \(stats(idle))")

        // 每敲一个字（第 5 块，正文）
        let target = m.editing!.blocks[4].id
        var noDraw: [Double] = []
        var t0 = m.block(target)!.text
        for _ in 0..<30 {
            t0 += "z"
            noDraw.append(ms { m.setText(target, t0); RunLoop.current.run(mode: .default, before: Date()); host.layoutSubtreeIfNeeded() })
        }
        log("keystroke (model + SwiftUI update + layout, no draw): \(stats(noDraw))")
        var text = m.block(target)!.text
        var model: [Double] = []
        for _ in 0..<200 {
            text += "y"
            model.append(ms { m.setText(target, text) })
        }
        settle()
        log("keystroke (model only): \(stats(model))")

        // 回车分块、删除合并
        var structural: [Double] = []
        for _ in 0..<20 {
            structural.append(ms { m.split(target, at: 3); settle() })
            if let i = m.index(of: target), let next = m.editing?.blocks[i + 1].id {
                structural.append(ms { m.backspaceAtStart(next); settle() })
            }
        }
        log("split / merge: \(stats(structural))")

        // 斜杠菜单开、关
        var slash: [Double] = []
        for _ in 0..<20 {
            slash.append(ms { m.slash = NotesModel.SlashState(block: target, anchor: 0, query: ""); settle() })
            slash.append(ms { m.slash = nil; settle() })
        }
        log("slash menu open / close: \(stats(slash))")

        // 切换页面
        var switching: [Double] = []
        for _ in 0..<10 {
            switching.append(ms { m.selection = "inbox"; settle() })
            switching.append(ms { m.selection = page.id; settle() })
        }
        log("switch pages (small ↔ 1500 blocks): \(stats(switching))")

        // 搜索（启动器每敲一个字搜一遍）
        var search: [Double] = []
        for q in ["l", "lo", "lor", "lore", "lorem", "x", "section 14", "不存在的词"] {  // l10n:keep 调试数据
            search.append(ms { _ = m.library.search(q, limit: 6) })
        }
        log("library search: \(stats(search))")
        window.orderOut(nil)
    }
}
