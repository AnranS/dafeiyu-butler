import Foundation
import PomeloCore

extension NotesModel {
    /// 示例数据（调试截图用，只在内存里）的两个数据库：读书清单（状态、关联作者、评分、标签、公式、编号、添加时间；
    /// 表格、分组的表格、看板、列表、画廊、日历）和作者（关联回书，汇总作品数、平均评分）。书名、人名、邮箱都是编的。
    /// 读书清单的 id（books）、视图（v1 表格、v2 看板）、第一行（r1）截图里要用，别改。
    /// 公式里写的字段名和字段名一样要翻译（英文界面下 prop("…") 才找得到）
    static func sampleDatabases(now: Date) -> [NotePage] {
        let cal = NoteFormula.defaultCalendar
        let monthStart = cal.dateInterval(of: .month, for: now)?.start ?? now
        /// 这个月的第几天（日历视图里有东西）
        func day(_ n: Int) -> String { NoteDatabase.formatDate(cal.date(byAdding: .day, value: n - 1, to: monthStart) ?? now) }
        func page(_ id: String, _ title: String, _ icon: String?, parent: String, kind: NotePageKind = .page, order: Double,
                  daysAgo: Double, props: [String: NoteValue]? = nil) -> NotePage {
            NotePage(meta: NoteMeta(id: id, title: title, icon: icon, parent: parent, kind: kind, created: now.addingTimeInterval(-daysAgo * 86400),
                                    updated: now.addingTimeInterval(-daysAgo * 43200), order: order, props: props))
        }

        // 读书清单
        let status = NoteProperty(id: "st", name: L("状态"), type: .status, options: [
            NoteSelectOption(id: "o1", name: L("想读"), color: .gray, group: .todo),
            NoteSelectOption(id: "o2", name: L("在读"), color: .blue, group: .inProgress),
            NoteSelectOption(id: "o3", name: L("读完"), color: .green, group: .complete),
        ])
        let tags = NoteProperty(id: "tg", name: L("标签"), type: .multiSelect, options: [
            NoteSelectOption(id: "t1", name: L("科幻"), color: .purple),
            NoteSelectOption(id: "t2", name: L("散文"), color: .orange),
            NoteSelectOption(id: "t3", name: L("编程"), color: .blue),
            NoteSelectOption(id: "t4", name: L("设计"), color: .pink),
            NoteSelectOption(id: "t5", name: L("历史"), color: .brown),
        ])
        let bookSchema = [
            NoteProperty(id: "title", name: L("书名"), type: .title), status,
            NoteProperty(id: "au", name: L("作者"), type: .relation, target: "authors"),
            NoteProperty(id: "sc", name: L("评分"), type: .number),
            NoteProperty(id: "fx", name: L("评价"), type: .formula,
                         formula: L("ifs(empty(prop(\"评分\")), \"还没打分\", prop(\"评分\") >= 9, \"必读\", prop(\"评分\") >= 8.5, \"值得一读\", \"一般\")")),
            NoteProperty(id: "pr", name: L("定价"), type: .number, format: .yuan),
            NoteProperty(id: "no", name: L("编号"), type: .uniqueID, prefix: "BOOK"),
            tags,
            NoteProperty(id: "rec", name: L("推荐"), type: .checkbox),
            NoteProperty(id: "dt", name: L("读完日期"), type: .date),
            NoteProperty(id: "ct", name: L("添加时间"), type: .createdTime),
        ]
        var books = page("books", L("读书清单"), "📚", parent: "home", kind: .database, order: 2, daysAgo: 30)
        books.meta.schema = bookSchema
        books.meta.views = [
            NoteView(id: "v1", name: L("全部"), type: .table, sorts: [NoteSort(prop: "sc", ascending: false)], hidden: ["ct"],
                     calculations: ["title": .countAll, "sc": .average, "pr": .sum, "rec": .percentChecked]),
            NoteView(id: "v3", name: L("按状态"), type: .table, groupBy: "st", hidden: ["tg", "dt", "ct", "no"],
                     calculations: ["title": .countAll, "sc": .average]),
            NoteView(id: "v2", name: L("看板"), type: .board, groupBy: "st", hidden: ["dt", "ct", "no", "pr"]),
            NoteView(id: "v4", name: L("列表"), type: .list, hidden: ["pr", "no", "tg", "dt", "ct", "rec"]),
            NoteView(id: "v5", name: L("画廊"), type: .gallery, hidden: ["pr", "no", "dt", "ct", "rec"]),
            NoteView(id: "v6", name: L("日历"), type: .calendar, calendarBy: "dt"),
        ]
        struct Book {
            var id, title, status: String
            var authors: [String]
            var score: Double?
            var tags: [String]
            var price: Double
            var finished: Int?
            var recommended = false
            var icon: String?
        }
        let list = [
            Book(id: "r1", title: L("深海来信"), status: "o3", authors: ["a1"], score: 9.5, tags: ["t1"], price: 59, finished: 2, recommended: true, icon: "🐋"),
            Book(id: "r2", title: L("鲸落之后"), status: "o2", authors: ["a1", "a2"], score: 8.6, tags: ["t1", "t2"], price: 45, recommended: true),
            Book(id: "r3", title: L("慢一点的城市"), status: "o1", authors: ["a2"], tags: ["t2"], price: 39),
            Book(id: "r4", title: L("雾中灯塔"), status: "o3", authors: ["a4"], score: 9.2, tags: ["t5"], price: 68, finished: 8, recommended: true, icon: "🗼"),
            Book(id: "r5", title: L("代码与诗"), status: "o2", authors: ["a3"], score: 8.9, tags: ["t3"], price: 79),
            Book(id: "r6", title: L("星图漫游指南"), status: "o3", authors: ["a1"], score: 8.1, tags: ["t1"], price: 52, finished: 13, icon: "🌌"),
            Book(id: "r7", title: L("纸上园林"), status: "o1", authors: ["a5"], tags: ["t4"], price: 88),
            Book(id: "r8", title: L("小镇修表匠"), status: "o3", authors: ["a4"], score: 7.6, tags: ["t5", "t2"], price: 42, finished: 13),
            Book(id: "r9", title: L("像素与纸"), status: "o3", authors: ["a5", "a3"], score: 8.8, tags: ["t4", "t3"], price: 96, finished: 20,
                 recommended: true),
        ]
        var pages = [books]
        for (i, b) in list.enumerated() {
            var props: [String: NoteValue] = ["st": .text(b.status), "au": .list(b.authors), "tg": .list(b.tags), "pr": .number(b.price),
                                              "rec": .bool(b.recommended), "no": .number(Double(i + 1))]
            if let s = b.score { props["sc"] = .number(s) }
            if let f = b.finished { props["dt"] = .text(day(f)) }
            var row = page(b.id, b.title, b.icon, parent: "books", order: Double(i + 1), daysAgo: Double(20 - i * 2), props: props)
            if b.id == "r1" {
                row.blocks = [NoteBlock(kind: .paragraph, text: L("一本写给海的书信集。读到第三章，作者在船上收到了十年前寄出的信。")),
                              NoteBlock(kind: .quote, text: L("潮水会把话带回来，只是换了一种口气。"))]
            }
            pages.append(row)
        }

        // 作者：关联回读书清单，汇总作品数、平均评分、最近读完的日期
        func rollup(_ id: String, _ name: String, _ target: String, _ fn: NoteRollupFunction, format: NoteNumberFormat? = nil) -> NoteProperty {
            NoteProperty(id: id, name: name, type: .rollup, rollup: NoteRollup(relation: "wk", target: target, function: fn), format: format)
        }
        let field = NoteProperty(id: "fd", name: L("领域"), type: .select, options: [
            NoteSelectOption(id: "f1", name: L("科幻"), color: .purple), NoteSelectOption(id: "f2", name: L("散文"), color: .orange),
            NoteSelectOption(id: "f3", name: L("技术"), color: .blue), NoteSelectOption(id: "f4", name: L("历史"), color: .brown),
            NoteSelectOption(id: "f5", name: L("设计"), color: .pink),
        ])
        var authors = page("authors", L("作者"), "✍️", parent: "home", kind: .database, order: 4, daysAgo: 25)
        authors.meta.schema = [
            NoteProperty(id: "title", name: L("姓名"), type: .title), field,
            NoteProperty(id: "wk", name: L("著作"), type: .relation, target: "books"),
            rollup("cnt", L("作品数"), "title", .countAll), rollup("avg", L("平均评分"), "sc", .average),
            rollup("rp", L("推荐的占比"), "rec", .percentChecked), rollup("last", L("最近读完"), "dt", .latest),
            NoteProperty(id: "em", name: L("邮箱"), type: .email),
        ]
        authors.meta.views = [NoteView(id: "w1", name: L("全部"), type: .table, sorts: [NoteSort(prop: "avg", ascending: false)],
                                       calculations: ["cnt": .sum])]
        let people: [(String, String, String, String)] = [
            ("a1", L("林小满"), "f1", "xiaoman@example.com"), ("a2", L("周远舟"), "f2", "yuanzhou@example.com"),
            ("a3", L("白砚池"), "f3", "yanchi@example.com"), ("a4", L("陈一苇"), "f4", "yiwei@example.com"),
            ("a5", L("苏青禾"), "f5", "qinghe@example.com"),
        ]
        pages.append(authors)
        for (i, p) in people.enumerated() {
            let works = list.filter { $0.authors.contains(p.0) }.map(\.id)
            pages.append(page(p.0, p.1, nil, parent: "authors", order: Double(i + 1), daysAgo: Double(24 - i),
                              props: ["fd": .text(p.2), "wk": .list(works), "em": .text(p.3)]))
        }
        return pages
    }
}
