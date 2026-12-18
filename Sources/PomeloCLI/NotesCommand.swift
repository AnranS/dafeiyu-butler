import Foundation
import PomeloCore

/// `dafeiyu notes`：笔记（和 App、MCP 共用一个文件夹，环境变量 DAFEIYU_NOTES_DIR 可以换）。不带子命令时列出页面树。
/// 只会新建、追加、导入和导出，不删东西
enum NotesCommand {
    static let usage = L("""
      notes [list] [--parent id] [--all]
                             笔记：页面树（子页面缩进，数据库写着有几行）；--parent 只看某个页面下面，--all 连数据库里的行也列出来
      notes search <文字>    搜索笔记的标题、正文和数据库里的值
      notes show <id|标题>   一个页面的内容（Markdown）；数据库列成表格
      notes add "标题" [--parent id] [--content "Markdown"] [--icon 📄] [--template 模板]
                             新建页面（--parent 是数据库时是往里加一行）；--content - 从标准输入读；
                             --template 用模板新建（标题可以不写，--content 接在模板后面）
      notes templates        有哪些模板（自带的和自己存的）
      notes append <id> "Markdown"   在页面最后追加内容（写 - 从标准输入读）
      notes import <路径…> [--parent id]
                             导入 Notion 导出的 .zip 或文件夹（“Markdown & CSV”）、Markdown 文件或文件夹、.csv（变成数据库）、
                             Word（.docx/.doc）、RTF、.odt、网页（.html）、印象笔记 / Evernote 导出的 .enex；都是新建的页面，不碰已有的
      notes export <id|标题> <文件夹>    这一页连同下级页面和图片导出成 Markdown（数据库另有 .csv）；
                                         目标写 xxx.pdf 导出 PDF，写 xxx.html 导出一个 HTML 文件（图片嵌在里面）
      notes export --all <文件夹>        全部页面导出成 Markdown
    """)

    static func run(_ args: [String], json: Bool) {
        var rest = args
        let sub = rest.first.map { $0.hasPrefix("-") ? "list" : $0.lowercased() } ?? "list"
        if let first = rest.first, !first.hasPrefix("-") { rest.removeFirst() }
        let o = Options(rest, json: json)
        let store = NoteStore()
        do {
            switch sub {
            case "list", "ls", "tree": try list(store, o, json: json)
            case "search", "find": try search(store, o, json: json)
            case "show", "get", "cat": try show(store, o, json: json)
            case "add", "new", "create": try add(store, o, json: json)
            case "templates", "template": templates(store, json: json)
            case "append": try append(store, o, json: json)
            case "import": try importFiles(store, o, json: json)
            case "export": try export(store, o, json: json)
            case "help", "-h", "--help": print(usage)
            default:
                fail(L("不认识的子命令：\(sub)\n") + usage, json: json)
            }
        } catch {
            fail((error as? NoteEdits.Failure)?.description ?? error.localizedDescription, json: json)
        }
    }

    // MARK: 参数

    /// --parent id 这样的选项和其余的位置参数。只认下面这几个选项：别的照原样当内容（Markdown 里的 --- 不会被当成选项）
    struct Options {
        var values: [String: String] = [:]
        var flags = Set<String>()
        var positional: [String] = []
        static let takesValue: [String: String] = ["--parent": "--parent", "-p": "--parent", "--content": "--content",
                                                   "-c": "--content", "--icon": "--icon", "--limit": "--limit", "-n": "--limit",
                                                   "--template": "--template", "-t": "--template"]
        static let switches: [String: String] = ["--all": "--all", "-a": "--all"]

        init(_ args: [String], json: Bool) {
            var i = 0
            while i < args.count {
                let a = args[i]
                if let key = Self.takesValue[a] {
                    guard i + 1 < args.count else { NotesCommand.fail(L("\(a) 后面要跟一个值"), json: json) }
                    values[key] = args[i + 1]
                    i += 2
                } else if let key = Self.switches[a] {
                    flags.insert(key)
                    i += 1
                } else if a.range(of: "^--[A-Za-z]", options: .regularExpression) != nil {
                    NotesCommand.fail(L("不认识的选项：\(a)\n") + NotesCommand.usage, json: json)
                } else {
                    positional.append(a)
                    i += 1
                }
            }
        }

        func value(_ k: String) -> String? { values[k] }
    }

    static func fail(_ message: String, json: Bool) -> Never {
        if json { JSONOut.fail(message) }
        FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
        exit(1)
    }

    /// “-” 是从标准输入读
    static func content(_ text: String?) -> String? {
        guard let text else { return nil }
        if text == "-" { return String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) }
        return text
    }

    // MARK: 输出

    static func icon(_ p: NotePage) -> String { p.meta.icon ?? (p.isDatabase ? "🗃️" : "📄") }

    /// 显示宽度：中文、emoji 算两格
    static func width(_ s: String) -> Int {
        s.reduce(0) { $0 + ($1.unicodeScalars.first.map { $0.value > 0x2E80 ? 2 : 1 } ?? 1) }
    }

    static func pad(_ s: String, _ w: Int) -> String { s + String(repeating: " ", count: max(0, w - width(s))) }

    /// 一行：📄 周报  k3j2m8x4q9ab  · 3 个子页面 · 2 小时前
    static func line(_ p: NotePage, in lib: NoteLibrary) -> String {
        var meta: [String] = []
        if p.isDatabase {
            meta.append(L("数据库 \(lib.rows(of: p.id).count) 行"))
        } else if !lib.isRow(p) {
            let n = lib.children(of: p.id).count
            if n > 0 { meta.append(L("\(n) 个子页面")) }
        }
        if p.meta.favorite { meta.append(L("收藏")) }
        meta.append(DateText.relative(p.meta.updated))
        return "\(icon(p)) \(p.displayTitle)  \(p.id)  · " + meta.joined(separator: " · ")
    }

    struct One: Encodable {
        let schema = JSONOut.schema
        let note: NoteSummaryJSON
    }

    // MARK: 子命令（以后的 import / export 也照这个样子加）

    struct ListOut: Encodable {
        let schema = JSONOut.schema
        let notes: [NoteSummaryJSON]
    }

    static func list(_ store: NoteStore, _ o: Options, json: Bool) throws {
        let lib = NoteLibrary(pages: store.loadAll())
        let all = o.flags.contains("--all")
        var top = lib.roots
        if let ref = o.value("--parent") {
            let parent = try NoteEdits.resolve(ref, in: lib)
            top = parent.isDatabase ? lib.rows(of: parent.id) : lib.children(of: parent.id)
        }
        // 深度优先展开：子页面缩进；数据库里的行只在 --all 时列（--parent 是数据库时本来就是列行）
        var out: [(page: NotePage, depth: Int)] = []
        var seen = Set<String>()
        func walk(_ p: NotePage, _ depth: Int) {
            guard seen.insert(p.id).inserted else { return }
            out.append((p, depth))
            let below = p.isDatabase ? (all ? lib.rows(of: p.id) : []) : lib.children(of: p.id)
            for c in below { walk(c, depth + 1) }
        }
        for p in top { walk(p, 0) }
        if json {
            JSONOut.emit(ListOut(notes: out.map { NoteSummaryJSON($0.page, in: lib, depth: $0.depth) }))
            return
        }
        if lib.pages.isEmpty {
            print(L("还没有笔记。用 dafeiyu notes add \"标题\" 新建一个。"))
            return
        }
        for (p, depth) in out { print(String(repeating: "  ", count: depth) + line(p, in: lib)) }
        let hiddenRows = all ? 0 : out.filter { $0.page.isDatabase }.reduce(0) { $0 + lib.rows(of: $1.page.id).count }
        print(L("\n\(out.count) 个页面") + (hiddenRows > 0 ? L("（数据库里的 \(hiddenRows) 行没列出来，--all 列全部）") : ""))
    }

    struct SearchOut: Encodable {
        let schema = JSONOut.schema
        let query: String
        let total: Int
        let results: [NoteHitJSON]
    }

    static func search(_ store: NoteStore, _ o: Options, json: Bool) throws {
        let q = o.positional.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { fail(L("要搜什么：dafeiyu notes search 文字"), json: json) }
        let lib = NoteLibrary(pages: store.loadAll())
        let hits = lib.search(q, limit: Int.max)
        let limit = max(1, o.value("--limit").flatMap { Int($0) } ?? 30)
        if json {
            JSONOut.emit(SearchOut(query: q, total: hits.count, results: hits.prefix(limit).map { NoteHitJSON($0, in: lib) }))
            return
        }
        for h in hits.prefix(limit) {
            guard let p = lib[h.id] else { continue }
            let where_ = lib.path(to: p.id).dropLast().map(\.displayTitle).joined(separator: " / ")
            print("\(icon(p)) \(p.displayTitle)  \(p.id)" + (where_.isEmpty ? "" : "  · \(where_)"))
            if !h.snippet.isEmpty { print("    " + h.snippet) }
        }
        print(hits.isEmpty ? L("没有找到“\(q)”") : L("\n找到 \(hits.count) 个") + (hits.count > limit ? L("，列了前 \(limit) 个（--limit 改）") : ""))
    }

    struct ShowOut: Encodable {
        let schema = JSONOut.schema
        let note: NoteDetailJSON
    }

    static func show(_ store: NoteStore, _ o: Options, json: Bool) throws {
        let ref = o.positional.joined(separator: " ")
        guard !ref.trimmingCharacters(in: .whitespaces).isEmpty else { fail(L("缺少页面 id 或标题（dafeiyu notes list 里看）"), json: json) }
        let lib = NoteLibrary(pages: store.loadAll())
        let page = try NoteEdits.resolve(ref, in: lib)
        if json {
            JSONOut.emit(ShowOut(note: NoteDetailJSON(page, in: lib, store: store, maxRows: Int.max)))
            return
        }
        print("# \(icon(page)) \(page.displayTitle)")
        let where_ = lib.path(to: page.id).dropLast().map(\.displayTitle).joined(separator: " / ")
        print("")
        print((where_.isEmpty ? "" : where_ + " · ") + L("更新于 \(TaskDates.short(page.meta.updated, calendar: .current))") + " · \(page.id)")
        // 数据库里的一行：各列的值
        if lib.isRow(page), let db = page.meta.parent.flatMap({ lib[$0] }) {
            let schema = NoteDatabase.normalized(db.meta.schema)
            let ctx = NoteDatabaseContext(library: lib)
            let values = schema.filter { $0.type != .title }.compactMap { p in
                NoteDatabase.display(page, p, in: ctx).map { L("- \(p.name)：\($0)") }
            }
            if !values.isEmpty { print("\n" + values.joined(separator: "\n")) }
        }
        let body = NoteMarkdown.markdown(from: page.blocks, title: { lib.title($0) })
        if !body.isEmpty { print("\n" + body) }
        if page.isDatabase { print("\n" + table(page, in: lib)) }
        // 正文里没有入口的子页面（从页面树里加的）列在最后
        let linked = Set(page.blocks.filter { $0.kind == .page }.map(\.text))
        let others = lib.children(of: page.id).filter { !linked.contains($0.id) }
        if !others.isEmpty {
            print("\n" + L("子页面"))
            for c in others { print("- [\(lib.title(c.id) ?? c.displayTitle)](\(c.id).md)") }
        }
    }

    /// 数据库的行列成 Markdown 表格（按第一个视图的排序，不筛选；格子太长的截断）
    static func table(_ db: NotePage, in lib: NoteLibrary) -> String {
        let schema = NoteDatabase.normalized(db.meta.schema)
        let order = NoteView(name: "", type: .table, sorts: db.meta.views?.first?.sorts ?? [])
        let ctx = NoteDatabaseContext(library: lib)
        let rows = NoteDatabase.query(lib.rows(of: db.id), schema: schema, view: order, in: ctx)
        guard !rows.isEmpty else { return L("（还没有行）") }
        func cell(_ s: String) -> String {
            var t = s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "|", with: "\\|")
            while width(t) > 40 { t.removeLast() }
            return t == s ? t : t + "…"
        }
        let header = schema.map { cell($0.name) }
        let body = rows.map { row in
            schema.map { p in cell(p.type == .title ? row.displayTitle : NoteDatabase.display(row, p, in: ctx) ?? "") }
        }
        let widths = header.indices.map { i in max(3, ([header[i]] + body.map { $0[i] }).map(width).max() ?? 3) }
        func line(_ cells: [String]) -> String { "| " + cells.enumerated().map { pad($1, widths[$0]) }.joined(separator: " | ") + " |" }
        let rule = "| " + widths.map { String(repeating: "-", count: $0) }.joined(separator: " | ") + " |"
        return ([line(header), rule] + body.map(line)).joined(separator: "\n") + L("\n\n\(rows.count) 行")
    }

    static func add(_ store: NoteStore, _ o: Options, json: Bool) throws {
        let title = o.positional.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let template = try o.value("--template").map { try NoteEdits.template($0, store: store) }
        guard !title.isEmpty || template != nil else { fail(L("缺少标题：dafeiyu notes add \"标题\""), json: json) }
        let text = content(o.value("--content"))
        let icon = o.value("--icon")
        var r: NoteEdits.Result
        if template == nil, let ref = o.value("--parent"), try NoteEdits.resolve(ref, in: NoteLibrary(pages: store.loadAll())).isDatabase {
            r = try NoteEdits.addRow(store, to: ref, title: title, markdown: text, icon: icon)
        } else {
            r = try NoteEdits.create(store, title: title, markdown: text, parent: o.value("--parent"), icon: icon, template: template)
        }
        if json {
            JSONOut.emit(One(note: NoteSummaryJSON(r.page, in: r.library, withPath: true)))
            return
        }
        print(L("已新建") + "  " + line(r.page, in: r.library) + (r.parent.map { "  " + L("（在“\($0.displayTitle)”里）") } ?? ""))
    }

    struct TemplatesOut: Encodable {
        struct Item: Encodable {
            let id: String
            let name: String
            let icon: String?
            let kind: String
            let builtIn: Bool
        }
        let schema = JSONOut.schema
        let templates: [Item]
    }

    static func templates(_ store: NoteStore, json: Bool) {
        let all = NoteTemplateStore(store: store).all()
        if json {
            JSONOut.emit(TemplatesOut(templates: all.map {
                .init(id: $0.id, name: $0.name, icon: $0.icon, kind: $0.kind.rawValue, builtIn: $0.builtIn)
            }))
            return
        }
        let nameWidth = all.map { width($0.name) }.max() ?? 0
        let idWidth = all.map { width($0.id) }.max() ?? 0
        for t in all {
            var meta = [t.kind == .database ? L("数据库") : L("页面")]
            if !t.builtIn { meta.append(L("自己存的")) }
            print("\(t.icon ?? "📄") \(pad(t.name, nameWidth))  \(pad(t.id, idWidth))  · " + meta.joined(separator: " · "))
        }
        print(L("\n用模板新建：dafeiyu notes add [\"标题\"] --template <id|名字>"))
    }

    static func append(_ store: NoteStore, _ o: Options, json: Bool) throws {
        guard let ref = o.positional.first else { fail(L("缺少页面 id：dafeiyu notes append <id> \"内容\""), json: json) }
        let rest = o.positional.dropFirst().joined(separator: " ")
        let text = content(rest.isEmpty ? o.value("--content") : rest) ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            fail(L("缺少要追加的内容：dafeiyu notes append <id> \"内容\""), json: json)
        }
        let r = try NoteEdits.append(store, to: ref, markdown: text)
        if json {
            JSONOut.emit(One(note: NoteSummaryJSON(r.page, in: r.library, withPath: true)))
            return
        }
        print(L("已追加 \(r.added) 块") + "  " + line(r.page, in: r.library))
    }

    // MARK: 导入导出

    struct ImportOut: Encodable {
        struct Skipped: Encodable {
            let path: String
            let reason: String
        }
        let schema = JSONOut.schema
        let note: NoteSummaryJSON?
        let pages: Int
        let databases: Int
        let rows: Int
        let attachments: Int
        let skipped: [Skipped]
    }

    static func importFiles(_ store: NoteStore, _ o: Options, json: Bool) throws {
        guard !o.positional.isEmpty else {
            fail(L("要导入什么：dafeiyu notes import <Notion 导出的 .zip 或文件夹、Markdown、.csv>"), json: json)
        }
        var parent: String?
        if let ref = o.value("--parent") { parent = try NoteEdits.resolve(ref, in: NoteLibrary(pages: store.loadAll())).id }
        var total = NoteImportReport()
        for path in o.positional {
            let r = try NoteImporter(store: store).importItem(at: path, parent: parent)
            total.rootID = total.rootID ?? r.rootID
            total.pages += r.pages
            total.databases += r.databases
            total.rows += r.rows
            total.attachments += r.attachments
            total.skipped += r.skipped
        }
        let lib = NoteLibrary(pages: store.loadAll())
        let root = total.rootID.flatMap { lib[$0] }
        if json {
            JSONOut.emit(ImportOut(note: root.map { NoteSummaryJSON($0, in: lib, withPath: true) }, pages: total.pages,
                                   databases: total.databases, rows: total.rows, attachments: total.attachments,
                                   skipped: total.skipped.map { .init(path: $0.path, reason: $0.reason) }))
            return
        }
        print(total.summary + (root.map { "  " + line($0, in: lib) } ?? ""))
        for s in total.skipped { print("  " + L("跳过") + "  \(s.path) — \(s.reason)") }
    }

    struct ExportOut: Encodable {
        let schema = JSONOut.schema
        let folder: String
        let files: [String]
    }

    static func export(_ store: NoteStore, _ o: Options, json: Bool) throws {
        let all = o.flags.contains("--all")
        guard let target = o.positional.last, o.positional.count >= (all ? 1 : 2) else {
            fail(L("要导出到哪里：dafeiyu notes export <id|标题> <文件夹>，或 dafeiyu notes export --all <文件夹>"), json: json)
        }
        let lib = NoteLibrary(pages: store.loadAll())
        let out = Paths.expand(target)
        var files: [String]
        if all {
            files = try NoteExporter.exportAll(library: lib, store: store, to: out)
        } else {
            let page = try NoteEdits.resolve(o.positional.dropLast().joined(separator: " "), in: lib)
            if out.lowercased().hasSuffix(".pdf") {
                try MainActor.assumeIsolated { try NoteExporter.writePDF(pageID: page.id, library: lib, store: store, to: out) }
                files = [out]
            } else if out.lowercased().hasSuffix(".html") || out.lowercased().hasSuffix(".htm") {
                try NoteExporter.writeHTML(pageID: page.id, library: lib, store: store, to: out)
                files = [out]
            } else {
                files = [try NoteExporter.exportMarkdown(pageID: page.id, library: lib, store: store, to: out)]
            }
        }
        if json {
            JSONOut.emit(ExportOut(folder: out, files: files))
            return
        }
        print(L("已导出到 \(out)"))
        for f in files { print("  " + f) }
    }
}
