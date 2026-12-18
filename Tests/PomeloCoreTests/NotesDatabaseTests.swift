import Foundation
import XCTest
@testable import PomeloCore

/// 数据库的新东西：公式、关联、汇总、编号、状态、表格底部的计算、分组、日历、新字段的筛选排序、文件格式的兼容。
/// 内容都是编的（书名、人名、邮箱都是虚构的）
final class NotesDatabaseTests: XCTestCase {
    var dir = ""
    let cal = NoteFormula.defaultCalendar
    lazy var now = NoteDatabase.parseDate("2026-12-18T10:30")!

    override func setUp() {
        dir = NSTemporaryDirectory() + "dfy-notes-db-tests-" + UUID().uuidString
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: dir)
    }

    // MARK: 小工具

    func date(_ s: String) -> Date { NoteDatabase.parseDate(s)! }

    func database(_ id: String, _ title: String, _ schema: [NoteProperty], views: [NoteView]? = nil) -> NotePage {
        NotePage(meta: NoteMeta(id: id, title: title, kind: .database, schema: schema, views: views))
    }

    func row(_ id: String, _ title: String, in db: String, _ props: [String: NoteValue] = [:], created: String = "2026-12-01T09:00",
             updated: String? = nil, order: Double = 0) -> NotePage {
        NotePage(meta: NoteMeta(id: id, title: title, parent: db, created: date(created), updated: updated.map(date), order: order,
                                props: props.isEmpty ? nil : props))
    }

    func ctx(_ pages: [NotePage]) -> NoteDatabaseContext { NoteDatabaseContext(pages: pages, now: now, calendar: cal) }

    /// 直接算一段公式；props 是 prop("名字") 取到的值
    func eval(_ s: String, _ props: [String: NoteFormula.Value] = [:]) -> NoteFormula.Value {
        NoteFormula.evaluate(s, in: NoteFormula.Environment(now: now, calendar: cal) { props[$0] ?? .error("没有“\($0)”") })
    }

    func assertError(_ s: String, contains part: String, file: StaticString = #filePath, line: UInt = #line) {
        let v = eval(s)
        guard let m = v.errorMessage else { return XCTFail("\(s) → \(v)，应该出错", file: file, line: line) }
        XCTAssertTrue(m.contains(part), "\(s) → \(m)", file: file, line: line)
    }

    func text(_ s: String, _ props: [String: NoteFormula.Value] = [:]) -> String? {
        if case .text(let t) = eval(s, props) { return t }
        return nil
    }

    func number(_ s: String, _ props: [String: NoteFormula.Value] = [:]) -> Double? {
        if case .number(let n) = eval(s, props) { return n }
        return nil
    }

    // MARK: 公式：词

    func testTokenizer() throws {
        let tokens = try NoteFormula.tokenize(#"prop("评分") >= 9.5 && !empty(x) || .5e1 != 'a\'b'"#).map(\.token)
        XCTAssertEqual(tokens, [.name("prop"), .symbol("("), .string("评分"), .symbol(")"), .symbol(">="), .number(9.5), .symbol("&&"),
                                .symbol("!"), .name("empty"), .symbol("("), .name("x"), .symbol(")"), .symbol("||"), .number(5),
                                .symbol("!="), .string("a'b")])
        // 中文输入法的标点、弯引号
        XCTAssertEqual(try NoteFormula.tokenize("if（true，“是”，「否」）").map(\.token),
                       [.name("if"), .symbol("("), .name("true"), .symbol(","), .string("是"), .symbol(","), .string("否"), .symbol(")")])
        XCTAssertEqual(try NoteFormula.tokenize("12 3.25 1e3 2E-2").map(\.token), [.number(12), .number(3.25), .number(1000), .number(0.02)])
        XCTAssertEqual(try NoteFormula.tokenize(#""a\nb\\c""#).map(\.token), [.string("a\nb\\c")])
        XCTAssertEqual(try NoteFormula.tokenize("  a  b").map(\.offset), [2, 5])
        XCTAssertThrowsError(try NoteFormula.tokenize(#""没写完"#)) { XCTAssertTrue("\($0)".contains("引号")) }
        XCTAssertThrowsError(try NoteFormula.tokenize("1 @ 2")) { XCTAssertTrue("\($0)".contains("@")) }
        XCTAssertThrowsError(try NoteFormula.tokenize(String(repeating: "1+", count: 2001) + "1")) { XCTAssertTrue("\($0)".contains("太长")) }
    }

    // MARK: 公式：语法

    func testPrecedenceAndAssociativity() {
        XCTAssertEqual(number("1 + 2 * 3"), 7)
        XCTAssertEqual(number("(1 + 2) * 3"), 9)
        XCTAssertEqual(number("10 - 4 - 3"), 3)
        XCTAssertEqual(number("2 ^ 3 ^ 2"), 512)
        XCTAssertEqual(number("-2 ^ 2"), -4)
        XCTAssertEqual(number("2 ^ -1"), 0.5)
        XCTAssertEqual(number("7 % 3"), 1)
        XCTAssertEqual(number("-(3)"), -3)
        XCTAssertEqual(number("--3"), 3)
        XCTAssertEqual(number("12 / 4 * 3"), 9)
        XCTAssertEqual(eval("1 + 2 == 3"), .bool(true))
        XCTAssertEqual(eval("1 + 2 = 3"), .bool(true))
        XCTAssertEqual(eval("not 1 == 2"), .bool(true))
        XCTAssertEqual(eval("!true and false"), .bool(false))
        XCTAssertEqual(eval("true or false and false"), .bool(true))
        XCTAssertEqual(eval("true || false && false"), .bool(true))
        XCTAssertEqual(eval("3 >= 3 and 2 < 1 or 4 != 5"), .bool(true))
        XCTAssertEqual(text(#"1 > 2 ? "大" : "小""#), "小")
        XCTAssertEqual(text(#"true ? false ? "a" : "b" : "c""#), "b")
        // .方法() 的写法：前面的值是第一个参数
        XCTAssertEqual(text(#""Hello".lower()"#), "hello")
        XCTAssertEqual(number(#""你好啊".length"#), 3)
        XCTAssertEqual(number("[3, 1, 2].sort().first()"), 1)
        XCTAssertEqual(text(#"prop("名").upper() + "!""#, ["名": .text("ab")]), "AB!")
        XCTAssertEqual(number("pi * 0"), 0)
        XCTAssertEqual(eval("TRUE"), .bool(true))
    }

    func testParseErrors() {
        assertError("foo(1)", contains: "foo")
        assertError("round()", contains: "round")
        assertError("if(true, 1)", contains: "3")
        assertError("状态 == 1", contains: #"prop("状态")"#)
        assertError("1 2", contains: "多出来")
        assertError("(1 + 2", contains: ")")
        assertError("1 +", contains: "没写完")
        assertError("* 2", contains: "*")
        assertError("x.", contains: "x")
        assertError(String(repeating: "(", count: 60) + "1" + String(repeating: ")", count: 60), contains: "太深")
        assertError((0..<150).map { _ in "1" }.joined(separator: "+"), contains: "太长")
        XCTAssertThrowsError(try NoteFormula.parse("   ")) { XCTAssertTrue("\($0)".contains("空")) }
        // 套得不太深的照常算
        XCTAssertEqual(number(String(repeating: "(", count: 30) + "1" + String(repeating: ")", count: 30)), 1)
        XCTAssertEqual(number((0..<60).map { _ in "1" }.joined(separator: "+")), 60)
    }

    // MARK: 公式：函数

    func testLogicAndTextFunctions() {
        XCTAssertEqual(number("if(true, 1, 1 / 0)"), 1)          // 只算用得到的那一支
        assertError("if(1, 2, 3)", contains: "真假值")
        XCTAssertEqual(text(#"ifs(false, "a", true, "b", "c")"#), "b")
        XCTAssertEqual(text(#"ifs(false, "a", "c")"#), "c")
        XCTAssertEqual(eval(#"ifs(false, "a")"#), .empty)
        for empty in [#"empty("")"#, "empty(0)", "empty([])", "empty(false)", #"empty(prop("空"))"#] {
            XCTAssertEqual(eval(empty, ["空": .empty]), .bool(true), empty)
        }
        XCTAssertEqual(eval(#"empty("a")"#), .bool(false))
        XCTAssertEqual(number(#"length("你好")"#), 2)
        XCTAssertEqual(number("length([1, 2, 3])"), 3)
        assertError("length(5)", contains: "length")
        XCTAssertEqual(eval(#"contains("abc", "b")"#), .bool(true))
        XCTAssertEqual(eval(#"contains(["a", "b"], "b")"#), .bool(true))
        XCTAssertEqual(eval(#"contains(["a"], "c")"#), .bool(false))
        XCTAssertEqual(text(##"replace("a1b2", "\\d", "#")"##), "a#b2")
        XCTAssertEqual(text(##"replaceAll("a1b2", "\\d", "#")"##), "a#b#")
        XCTAssertEqual(text(#"replaceAll("2026-12-18", "(\\d+)-(\\d+)-(\\d+)", "$3/$2")"#), "18/12")
        assertError(#"replace("abc", "[", "x")"#, contains: "正则")
        XCTAssertEqual(text(#"lower("ABC")"#), "abc")
        XCTAssertEqual(text(#"upper("abc")"#), "ABC")
        XCTAssertEqual(text(#"trim("  a b  ")"#), "a b")
        XCTAssertEqual(text(#"concat("a", "b", 1)"#), "ab1")
        XCTAssertEqual(eval("concat([1], [2, 3])"), .list([.number(1), .number(2), .number(3)]))
        XCTAssertEqual(text(#"join(["a", "b"], "-")"#), "a-b")
        XCTAssertEqual(text(#"join("-", "a", "b")"#), "a-b")
        XCTAssertEqual(text(#"slice("abcdef", 1, 3)"#), "bc")
        XCTAssertEqual(text(#"slice("abcdef", -2)"#), "ef")
        XCTAssertEqual(eval("slice([1, 2, 3], 1)"), .list([.number(2), .number(3)]))
        XCTAssertEqual(eval(#"split("a,b", ",")"#), .list([.text("a"), .text("b")]))
        XCTAssertEqual(eval(#"test("abc123", "\\d+")"#), .bool(true))
        XCTAssertEqual(number(#"toNumber("42")"#), 42)
        XCTAssertEqual(number(#"toNumber("1,234.5")"#), 1234.5)
        XCTAssertEqual(eval(#"toNumber("abc")"#), .empty)
        XCTAssertEqual(number("toNumber(true)"), 1)
        XCTAssertEqual(text("format(3.5)"), "3.5")
        XCTAssertEqual(text("format(true)"), "true")
        XCTAssertEqual(text("format([1, 2])"), "1, 2")
        XCTAssertEqual(number("at([5, 6, 7], -1)"), 7)
        XCTAssertEqual(eval("at([5], 3)"), .empty)
        XCTAssertEqual(eval("reverse([1, 2])"), .list([.number(2), .number(1)]))
        XCTAssertEqual(eval("unique([1, 1, 2])"), .list([.number(1), .number(2)]))
        XCTAssertEqual(number("last([1, 2])"), 2)
    }

    func testMathFunctions() {
        XCTAssertEqual(number("round(2.3456, 2)"), 2.35)
        XCTAssertEqual(number("round(2.5)"), 3)
        XCTAssertEqual(number("round(-2.5)"), -3)
        XCTAssertEqual(number("round(1234, -2)"), 1200)
        XCTAssertEqual(number("floor(2.7)"), 2)
        XCTAssertEqual(number("ceil(2.1)"), 3)
        XCTAssertEqual(number("abs(-3)"), 3)
        XCTAssertEqual(number("sqrt(16)"), 4)
        assertError("sqrt(-1)", contains: "负数")
        XCTAssertEqual(number("min(3, 1, 2)"), 1)
        XCTAssertEqual(number("max([1, 5], 3)"), 5)
        XCTAssertEqual(number("sum(1, [2, 3])"), 6)
        XCTAssertEqual(eval("min([])"), .empty)
        XCTAssertEqual(number("sum([])"), 0)
        XCTAssertEqual(number("pow(2, 10)"), 1024)
        assertError(#"min(1, "a")"#, contains: "数字")
        assertError("1 / 0", contains: "0")
        assertError("5 % 0", contains: "0")
        assertError("10 ^ 400", contains: "太大")
    }

    func testDateFunctions() {
        XCTAssertEqual(eval("now()"), .date(now, time: true))
        XCTAssertEqual(eval("today()"), .date(cal.startOfDay(for: now), time: false))
        XCTAssertEqual(text(#"formatDate(dateAdd(today(), 3, "days"), "YYYY-MM-DD")"#), "2026-12-21")
        XCTAssertEqual(text(#"formatDate(dateSubtract(today(), 1, "months"), "YYYY-MM-DD")"#), "2026-11-18")
        XCTAssertEqual(text(#"formatDate(dateAdd(today(), 2, "天"), "YYYY-MM-DD")"#), "2026-12-20")
        XCTAssertEqual(text(#"formatDate(dateAdd(today(), 1, "quarter"), "YYYY-MM-DD")"#), "2027-03-18")
        // 加小时：变成带时分的
        if case .date(_, let time) = eval(#"dateAdd(today(), 2, "hours")"#) { XCTAssertTrue(time) } else { XCTFail() }
        XCTAssertEqual(number(#"dateBetween(dateAdd(today(), 10, "days"), today(), "days")"#), 10)
        XCTAssertEqual(number(#"dateBetween(today(), dateAdd(today(), 3, "months"), "months")"#), -3)
        XCTAssertEqual(number(#"dateBetween(dateAdd(today(), 15, "days"), today(), "weeks")"#), 2)
        XCTAssertEqual(number(#"dateBetween(now(), today(), "hours")"#), 10)
        XCTAssertEqual(text(#"formatDate(now(), "YYYY年M月D日 HH:mm")"#), "2026年12月18日 10:30")
        XCTAssertEqual(text(#"formatDate(now(), "[Q]Q YY/MM/DD h:mm a")"#), "Q4 26/12/18 10:30 am")
        XCTAssertEqual(number("year(now())"), 2026)
        XCTAssertEqual(number("month(now())"), 12)
        XCTAssertEqual(number("day(now())"), 18)
        XCTAssertEqual(number("date(now())"), 18)
        XCTAssertEqual(number("weekday(now())"), 5)   // 2026-12-18 是星期五
        XCTAssertEqual(number("hour(now())"), 10)
        XCTAssertEqual(number("minute(now())"), 30)
        XCTAssertEqual(text("format(today())"), "2026-12-18")
        XCTAssertEqual(text("format(now())"), "2026-12-18 10:30")
        XCTAssertEqual(eval(#"dateAdd(prop("空"), 1, "days")"#, ["空": .empty]), .empty)
        assertError(#"dateAdd(today(), 1, "fortnights")"#, contains: "fortnights")
        assertError(#"dateAdd(1, 1, "days")"#, contains: "日期")
        assertError("now() + 1", contains: "dateAdd")
        assertError("now() - today()", contains: "dateBetween")
        XCTAssertEqual(eval("now() > today()"), .bool(true))
    }

    func testTypeRulesAndEmptyValues() {
        assertError(#""a" * 2"#, contains: "数字")
        assertError("1 + true", contains: "+")
        assertError(#""a" < 1"#, contains: "比大小")
        assertError("-\"a\"", contains: "负号")
        XCTAssertEqual(text(#""总数：" + 3"#), "总数：3")
        XCTAssertEqual(text(#"1 + "a""#), "1a")
        XCTAssertEqual(text(#""是" + true"#), "是true")
        XCTAssertEqual(eval("[1] + [2]"), .list([.number(1), .number(2)]))
        // 没填的数字：加减当 0，比大小不成立，和空文字相等
        XCTAssertEqual(number(#"prop("数量") + 1"#, ["数量": .empty]), 1)
        XCTAssertEqual(eval(#"prop("数量") > 5"#, ["数量": .empty]), .bool(false))
        XCTAssertEqual(eval(#"prop("空") == """#, ["空": .empty]), .bool(true))
        XCTAssertEqual(eval(#"if(prop("空"), 1, 2)"#, ["空": .empty]), .number(2))
        XCTAssertEqual(eval(#"1 == "1""#), .bool(false))
        // 出错一路带出来
        XCTAssertEqual(eval(#"1 + prop("坏的")"#, ["坏的": .error("坏了")]), .error("坏了"))
        XCTAssertEqual(eval(#"empty(prop("坏的"))"#, ["坏的": .error("坏了")]), .error("坏了"))
        assertError(#"prop("没有的")"#, contains: "没有的")
        assertError("prop(1)", contains: "字段名")
    }

    // MARK: 公式：在数据库里

    func formulaDB() -> (pages: [NotePage], schema: [NoteProperty]) {
        var schema = [NoteProperty(id: "title", name: "名称", type: .title), NoteProperty(id: "n", name: "数量", type: .number),
                      NoteProperty(id: "f1", name: "两倍", type: .formula, formula: #"prop("数量") * 2"#),
                      NoteProperty(id: "f2", name: "加一", type: .formula, formula: #"prop("两倍") + 1"#),
                      NoteProperty(id: "c1", name: "甲", type: .formula, formula: #"prop("乙") + 1"#),
                      NoteProperty(id: "c2", name: "乙", type: .formula, formula: #"prop("甲") + 1"#),
                      NoteProperty(id: "me", name: "自己", type: .formula, formula: #"prop("自己")"#),
                      NoteProperty(id: "bad", name: "写错", type: .formula, formula: "1 +"),
                      NoteProperty(id: "big", name: "大", type: .formula, formula: #"prop("数量") > 2"#),
                      NoteProperty(id: "when", name: "何时", type: .formula, formula: #"dateAdd(prop("创建"), 1, "days")"#),
                      NoteProperty(id: "ct", name: "创建", type: .createdTime)]
        schema.append(NoteProperty(id: "p0", name: "p0", type: .formula, formula: #"prop("数量")"#))
        for k in 1..<10 { schema.append(NoteProperty(id: "p\(k)", name: "p\(k)", type: .formula, formula: #"prop("p\#(k - 1)") + 1"#)) }
        let db = database("db", "表", schema)
        return ([db, row("r1", "一", in: "db", ["n": .number(3)]), row("r2", "二", in: "db", ["n": .number(1)])], schema)
    }

    func testFormulasInDatabaseCyclesAndDepth() {
        let (pages, schema) = formulaDB()
        func p(_ id: String) -> NoteProperty { schema.first { $0.id == id }! }
        let c = ctx(pages)
        let r1 = pages[1]
        XCTAssertEqual(c.computed(r1, p("f1")), .number(6))
        XCTAssertEqual(c.computed(r1, p("f2")), .number(7))
        XCTAssertEqual(NoteDatabase.display(r1, p("f2"), in: c), "7")
        XCTAssertEqual(NoteDatabase.value(r1, p("big"), in: c), .bool(true))
        XCTAssertEqual(NoteDatabase.display(r1, p("big"), in: c), "是")
        XCTAssertEqual(NoteDatabase.display(r1, p("when"), in: c), "2026-12-02 09:00")
        // 循环引用、引用自己：出错（不会卡死）
        XCTAssertTrue(c.computed(r1, p("c1")).errorMessage?.contains("循环") == true)
        XCTAssertTrue(c.computed(r1, p("c2")).errorMessage?.contains("循环") == true)
        XCTAssertTrue(c.computed(r1, p("me")).errorMessage?.contains("循环") == true)
        XCTAssertNil(NoteDatabase.display(r1, p("me"), in: c))
        XCTAssertNil(NoteDatabase.value(r1, p("me"), in: c))
        XCTAssertTrue(c.computed(r1, p("bad")).errorMessage?.contains("没写完") == true)
        // 一层套一层：太深的出错，浅的照常（太深的那次没把中间的结果记成出错）
        XCTAssertTrue(c.computed(r1, p("p9")).errorMessage?.contains("太深") == true)
        XCTAssertEqual(c.computed(r1, p("p5")), .number(8))
        XCTAssertEqual(ctx(pages).computed(r1, p("p7")), .number(10))
        XCTAssertTrue(ctx(pages).computed(r1, p("p8")).errorMessage?.contains("太深") == true)
        // 公式编辑器的预览：不记结果
        XCTAssertEqual(c.evaluate(#"prop("数量") + prop("两倍")"#, row: r1), .number(9))
        XCTAssertEqual(c.evaluate("", row: r1), .empty)
        // 数据库页面不在里面时（只有行）：按查询时传进来的字段找
        let bare = ctx(Array(pages.dropFirst()))
        let rows = NoteDatabase.query(Array(pages.dropFirst()), schema: schema, view: NoteView(name: "t", type: .table,
                                                                                               sorts: [NoteSort(prop: "f1", ascending: false)]), in: bare)
        XCTAssertEqual(rows.map(\.id), ["r1", "r2"])
        XCTAssertEqual(bare.computed(r1, p("f1")), .number(6))
    }

    // MARK: 关联、汇总

    /// 编的书和作者：作者 → 著作（关联书）+ 各种汇总；书 → 作者（关联作者）
    func library() -> (pages: [NotePage], books: [NoteProperty], authors: [NoteProperty]) {
        let tags = NoteProperty(id: "tags", name: "标签", type: .multiSelect, options: [NoteSelectOption(id: "t1", name: "科幻"),
                                                                                       NoteSelectOption(id: "t2", name: "历史")])
        let books = [NoteProperty(id: "title", name: "书名", type: .title), NoteProperty(id: "score", name: "评分", type: .number),
                     NoteProperty(id: "done", name: "读完", type: .checkbox), NoteProperty(id: "day", name: "日期", type: .date), tags,
                     NoteProperty(id: "by", name: "作者", type: .relation, target: "authors"),
                     NoteProperty(id: "nby", name: "几位作者", type: .formula, formula: #"length(prop("作者"))"#)]
        func rollup(_ id: String, _ target: String, _ fn: NoteRollupFunction) -> NoteProperty {
            NoteProperty(id: id, name: id, type: .rollup, rollup: NoteRollup(relation: "works", target: target, function: fn))
        }
        let authors = [NoteProperty(id: "title", name: "姓名", type: .title), NoteProperty(id: "works", name: "著作", type: .relation, target: "books"),
                       rollup("show", "title", .showOriginal), rollup("count", "score", .countAll), rollup("values", "score", .countValues),
                       rollup("unique", "tags", .countUnique), rollup("sum", "score", .sum), rollup("avg", "score", .average),
                       rollup("median", "score", .median), rollup("min", "score", .min), rollup("max", "score", .max),
                       rollup("range", "score", .range), rollup("checked", "done", .checked), rollup("pct", "done", .percentChecked),
                       rollup("early", "day", .earliest), rollup("late", "day", .latest), rollup("nby", "nby", .sum),
                       rollup("unset", "", .sum), rollup("unsetCount", "", .countAll)]
        let pages = [
            database("books", "书", books), database("authors", "作者", authors), database("other", "别的", [NoteProperty(id: "title", name: "名", type: .title)]),
            row("b1", "书一", in: "books", ["score": .number(9), "done": .bool(true), "day": .text("2026-11-01"), "tags": .list(["t1"]),
                                           "by": .list(["a1", "a2", "gone", "a1", "x1"])], order: 1),
            row("b2", "书二", in: "books", ["score": .number(7), "done": .bool(false), "day": .text("2026-12-05"), "tags": .list(["t1", "t2"]),
                                           "by": .list(["a2"])], order: 2),
            row("b3", "书三", in: "books", ["done": .bool(true)], order: 3),
            row("a1", "林小满", in: "authors", ["works": .list(["b1", "b2", "b3"])], order: 1),
            row("a2", "周远舟", in: "authors", ["works": .list(["b2"])], order: 2),
            row("a3", "白芷", in: "authors", order: 3),
            row("x1", "别处的行", in: "other"),
        ]
        return (pages, books, authors)
    }

    func testRelationsSkipMissingAndForeignRows() {
        let (pages, books, _) = library()
        let c = ctx(pages)
        let by = books.first { $0.id == "by" }!
        let b1 = pages.first { $0.id == "b1" }!
        // 不在了的、重复的、不在目标数据库里的都跳过
        XCTAssertEqual(c.related(b1, by).map(\.id), ["a1", "a2"])
        XCTAssertEqual(NoteDatabase.value(b1, by, in: c), .list(["a1", "a2"]))
        XCTAssertEqual(NoteDatabase.display(b1, by, in: c), "林小满, 周远舟")
        XCTAssertEqual(c.formulaValue(b1, by), .list([.text("林小满"), .text("周远舟")]))
        XCTAssertEqual(c.computed(b1, books.first { $0.id == "nby" }!), .number(2))
        // 存着的值原样不动（行恢复回来以后关联也回来）
        XCTAssertEqual(b1.meta.props?["by"]?.list?.count, 5)
        XCTAssertNil(NoteDatabase.display(.list(["a1"]), by))   // 不带页面的显示：关联要看别的页面，没有
        let b3 = pages.first { $0.id == "b3" }!
        XCTAssertNil(NoteDatabase.value(b3, by, in: c))
        XCTAssertNil(NoteDatabase.display(b3, by, in: c))
    }

    func testRollupFunctions() {
        let (pages, _, authors) = library()
        let c = ctx(pages)
        let a1 = pages.first { $0.id == "a1" }!
        func show(_ id: String) -> String? { NoteDatabase.display(a1, authors.first { $0.id == id }!, in: c) }
        XCTAssertEqual(show("show"), "书一, 书二, 书三")
        XCTAssertEqual(show("count"), "3")
        XCTAssertEqual(show("values"), "2")
        XCTAssertEqual(show("unique"), "2")          // 科幻、科幻、历史
        XCTAssertEqual(show("sum"), "16")
        XCTAssertEqual(show("avg"), "8")
        XCTAssertEqual(show("median"), "8")
        XCTAssertEqual(show("min"), "7")
        XCTAssertEqual(show("max"), "9")
        XCTAssertEqual(show("range"), "2")
        XCTAssertEqual(show("checked"), "2")
        XCTAssertEqual(show("pct"), "66.67%")
        XCTAssertEqual(show("early"), "2026-11-01")
        XCTAssertEqual(show("late"), "2026-12-05")
        XCTAssertEqual(show("nby"), "3")             // 汇总那边的公式：书一 2 位、书二 1 位、书三 0 位
        XCTAssertNil(show("unset"))                  // 没选那边的字段
        XCTAssertEqual(show("unsetCount"), "3")
        // 没有关联的行
        let a3 = pages.first { $0.id == "a3" }!
        XCTAssertEqual(NoteDatabase.display(a3, authors.first { $0.id == "count" }!, in: c), "0")
        XCTAssertEqual(NoteDatabase.display(a3, authors.first { $0.id == "sum" }!, in: c), "0")
        XCTAssertNil(NoteDatabase.display(a3, authors.first { $0.id == "avg" }!, in: c))
        XCTAssertNil(NoteDatabase.display(a3, authors.first { $0.id == "pct" }!, in: c))
        // 纯函数
        let vals: [NoteFormula.Value] = [.number(4), .empty, .list([.number(1), .number(10)]), .error("x"), .text("")]
        XCTAssertEqual(NoteDatabase.rollup(.countAll, values: vals), .number(5))
        XCTAssertEqual(NoteDatabase.rollup(.countValues, values: vals), .number(3))
        XCTAssertEqual(NoteDatabase.rollup(.median, values: vals), .number(4))
        XCTAssertEqual(NoteDatabase.rollup(.range, values: vals), .number(9))
        XCTAssertEqual(NoteDatabase.rollup(.showOriginal, values: vals), .list([.number(4), .number(1), .number(10)]))
        XCTAssertEqual(NoteDatabase.rollup(.average, values: []), .empty)
        XCTAssertEqual(NoteDatabase.rollup(.percentChecked, values: [.bool(true), .bool(false), .bool(false), .bool(true)]), .number(0.5))
        XCTAssertEqual(NoteDatabase.ops(for: authors.first { $0.id == "sum" }!), NoteDatabase.ops(for: .number))
        XCTAssertEqual(NoteDatabase.ops(for: authors.first { $0.id == "early" }!), NoteDatabase.ops(for: .date))
        XCTAssertEqual(NoteDatabase.ops(for: authors.first { $0.id == "show" }!), [.contains, .notContains, .isEmpty, .isNotEmpty])
    }

    func testRollupThroughRelationCycleDoesNotHang() {
        // 甲库的汇总看乙库的公式，乙库的公式又看甲库的汇总
        let a = [NoteProperty(id: "title", name: "名", type: .title), NoteProperty(id: "rel", name: "连", type: .relation, target: "B"),
                 NoteProperty(id: "sum", name: "合计", type: .rollup, rollup: NoteRollup(relation: "rel", target: "f", function: .sum))]
        let b = [NoteProperty(id: "title", name: "名", type: .title), NoteProperty(id: "back", name: "回", type: .relation, target: "A"),
                 NoteProperty(id: "back2", name: "回的合计", type: .rollup, rollup: NoteRollup(relation: "back", target: "sum", function: .sum)),
                 NoteProperty(id: "f", name: "f", type: .formula, formula: #"prop("回的合计") + 1"#)]
        let pages = [database("A", "甲", a), database("B", "乙", b),
                     row("x", "x", in: "A", ["rel": .list(["y"])]), row("y", "y", in: "B", ["back": .list(["x"])])]
        // 不会卡死；环上的三个都出错，不管从哪个开始算
        let c = ctx(pages)
        XCTAssertTrue(c.computed(pages[2], a[2]).errorMessage?.contains("循环") == true)
        XCTAssertTrue(c.computed(pages[3], b[3]).errorMessage?.contains("循环") == true)
        XCTAssertTrue(c.computed(pages[3], b[2]).errorMessage?.contains("循环") == true)
        let other = ctx(pages)
        XCTAssertTrue(other.computed(pages[3], b[2]).errorMessage?.contains("循环") == true)
        XCTAssertTrue(other.computed(pages[2], a[2]).errorMessage?.contains("循环") == true)
        XCTAssertNil(NoteDatabase.display(pages[2], a[2], in: other))
    }

    // MARK: 编号

    func testUniqueIDs() throws {
        let uid = NoteProperty(id: "uid", name: "编号", type: .uniqueID, prefix: "TASK")
        let rows = [row("a", "甲", in: "db", created: "2026-12-03T09:00"), row("b", "乙", in: "db", created: "2026-12-01T09:00"),
                    row("c", "丙", in: "db", created: "2026-12-02T09:00")]
        XCTAssertEqual(NoteDatabase.numbered(rows).map { "\($0.id)\($0.number)" }, ["b1", "c2", "a3"])
        var numbered = rows
        numbered[0].meta.props = ["uid": .number(7)]
        numbered[1].meta.props = ["uid": .number(2)]
        XCTAssertEqual(NoteDatabase.nextUniqueID(uid, rows: numbered), 8)
        XCTAssertEqual(NoteDatabase.nextUniqueID(uid, rows: []), 1)
        var props: [String: NoteValue] = [:]
        NoteDatabase.assignUniqueIDs(&props, schema: [uid, NoteProperty(id: "x", name: "x", type: .text)], existing: numbered)
        XCTAssertEqual(props, ["uid": .number(8)])
        XCTAssertEqual(NoteDatabase.display(.number(12), uid), "TASK-12")
        XCTAssertEqual(NoteDatabase.display(.number(12), NoteProperty(name: "n", type: .uniqueID)), "12")
        let c = ctx([])
        XCTAssertEqual(NoteDatabase.display(numbered[0], uid, in: c), "TASK-7")
        // 筛选：写不写前缀都行
        for (value, expect) in [("TASK-2", ["a"]), ("2", ["a"]), ("", ["a", "b", "c"])] {
            let f = NoteFilter(prop: "uid", op: .greater, value: value)
            XCTAssertEqual(numbered.filter { NoteDatabase.matches(f, row: $0, schema: [uid], in: c) }.map(\.id), expect, value)
        }

        // 写文件：新行接着编号；最近删除里的号也不再用；自动算的字段不能填
        let store = NoteStore(directory: dir)
        let db = try store.create(title: "任务", kind: .database, schema: [NoteProperty(id: "title", name: "名称", type: .title), uid,
                                                                         NoteProperty(id: "ct", name: "创建", type: .createdTime)])
        let one = try NoteEdits.addRow(store, to: db.id, title: "一").page
        let two = try NoteEdits.addRow(store, to: db.id, title: "二").page
        XCTAssertEqual(one.meta.props?["uid"], .number(1))
        XCTAssertEqual(two.meta.props?["uid"], .number(2))
        try store.trash(two.id)
        XCTAssertEqual(try NoteEdits.addRow(store, to: db.id, title: "三").page.meta.props?["uid"], .number(3))
        XCTAssertThrowsError(try NoteEdits.addRow(store, to: db.id, title: "四", properties: ["编号": .number(9)])) { e in
            XCTAssertEqual(e as? NoteEdits.Failure, .readOnly(property: "编号", type: .uniqueID))
            XCTAssertTrue(PomeloMCP.noteEnglish(e).contains("computed"))
        }
        XCTAssertThrowsError(try NoteEdits.addRow(store, to: db.id, title: "四", properties: ["创建": .text("2026-12-01")]))
        // null 当没写
        XCTAssertNoThrow(try NoteEdits.addRow(store, to: db.id, title: "四", properties: ["创建": .null]))
    }

    // MARK: 状态

    func testStatusGroupsSortAndFilter() {
        let status = NoteProperty(id: "st", name: "状态", type: .status, options: [
            NoteSelectOption(id: "done", name: "已完成", color: .green, group: .complete),
            NoteSelectOption(id: "todo", name: "未开始", color: .gray, group: .todo),
            NoteSelectOption(id: "wait", name: "等待", color: .orange),               // 没写组：当未开始
            NoteSelectOption(id: "doing", name: "进行中", color: .blue, group: .inProgress),
        ])
        let schema = [NoteProperty(id: "title", name: "名称", type: .title), status]
        let rows = [row("1", "甲", in: "db", ["st": .text("done")], order: 1), row("2", "乙", in: "db", ["st": .text("doing")], order: 2),
                    row("3", "丙", in: "db", order: 3), row("4", "丁", in: "db", ["st": .text("wait")], order: 4),
                    row("5", "戊", in: "db", ["st": .text("todo")], order: 5)]
        XCTAssertEqual(NoteDatabase.statusOrdered(status.options).map(\.id), ["todo", "wait", "doing", "done"])
        XCTAssertEqual(NoteDatabase.grouped(rows, by: status).map(\.id), ["__none", "todo", "wait", "doing", "done"])
        let c = ctx([])
        let sorted = NoteDatabase.query(rows, schema: schema, view: NoteView(name: "t", type: .table, sorts: [NoteSort(prop: "st")]), in: c)
        XCTAssertEqual(sorted.map(\.meta.title), ["戊", "丁", "乙", "甲", "丙"])
        let f = NoteFilter(prop: "st", op: .equals, value: "doing")
        XCTAssertEqual(NoteDatabase.query(rows, schema: schema, view: NoteView(name: "t", type: .table, filters: [f]), in: c).map(\.id), ["2"])
        XCTAssertEqual(NoteDatabase.display(.text("wait"), status), "等待")
        XCTAssertEqual(NoteDatabase.ops(for: .status), [.equals, .notEquals, .isEmpty, .isNotEmpty])
        // 新数据库的状态字段：三组各一个；看板按它分列
        let fresh = NoteDatabase.newSchema()
        XCTAssertEqual(fresh[1].type, .status)
        XCTAssertEqual(fresh[1].options.map(\.statusGroup), [.todo, .inProgress, .complete])
        XCTAssertEqual(NoteDatabase.newViews(schema: fresh).last?.groupBy, fresh[1].id)
        XCTAssertEqual(NoteDatabase.groupProperty(NoteView(name: "b", type: .board), schema: fresh)?.id, fresh[1].id)
    }

    // MARK: 分组

    func testGrouping() {
        let select = NoteProperty(id: "s", name: "选", type: .select, options: [NoteSelectOption(id: "x", name: "X"),
                                                                               NoteSelectOption(id: "y", name: "Y"),
                                                                               NoteSelectOption(id: "z", name: "Z")])
        let multi = NoteProperty(id: "m", name: "多", type: .multiSelect, options: [NoteSelectOption(id: "a", name: "A"),
                                                                                   NoteSelectOption(id: "b", name: "B")])
        let check = NoteProperty(id: "c", name: "勾", type: .checkbox)
        let schema = [NoteProperty(id: "title", name: "名称", type: .title), select, multi, check]
        let rows = [row("1", "甲", in: "db", ["s": .text("x"), "m": .list(["a", "b"]), "c": .bool(true)], order: 1),
                    row("2", "乙", in: "db", ["s": .text("gone"), "m": .list(["b"])], order: 2),
                    row("3", "丙", in: "db", ["s": .text("y")], order: 3)]
        // 单选：没有的选项、没填的进“没有”；hideEmpty 不列空的组
        XCTAssertEqual(NoteDatabase.grouped(rows, by: select).map(\.id), ["__none", "x", "y", "z"])
        XCTAssertEqual(NoteDatabase.grouped(rows, by: select, hideEmpty: true).map(\.id), ["__none", "x", "y"])
        // 多选：一行在它的每个选项下面各出现一次
        let byMulti = NoteDatabase.grouped(rows, by: multi)
        XCTAssertEqual(byMulti.map(\.id), ["__none", "a", "b"])
        XCTAssertEqual(byMulti.map { $0.rows.map(\.id) }, [["3"], ["1"], ["1", "2"]])
        // 勾选框：未勾选、已勾选两组（没填的算未勾选）
        let byCheck = NoteDatabase.grouped(rows, by: check)
        XCTAssertEqual(byCheck.map(\.id), [NoteDatabase.uncheckedGroup, NoteDatabase.checkedGroup])
        XCTAssertEqual(byCheck.map { $0.rows.map(\.id) }, [["2", "3"], ["1"]])
        // 表格只按指定的分组（多选也行）；看板不按多选，退回第一个单选
        XCTAssertNil(NoteDatabase.groupProperty(NoteView(name: "t", type: .table), schema: schema))
        XCTAssertEqual(NoteDatabase.groupProperty(NoteView(name: "t", type: .table, groupBy: "m"), schema: schema)?.id, "m")
        XCTAssertEqual(NoteDatabase.groupProperty(NoteView(name: "t", type: .list, groupBy: "c"), schema: schema)?.id, "c")
        XCTAssertEqual(NoteDatabase.groupProperty(NoteView(name: "b", type: .board, groupBy: "m"), schema: schema)?.id, "s")
        XCTAssertNil(NoteDatabase.groupProperty(NoteView(name: "t", type: .gallery, groupBy: "title"), schema: schema))
        // 拖进某一组时的新值
        XCTAssertEqual(NoteDatabase.valueForGroup(byCheck[1].option, prop: check, current: nil), .bool(true))
        XCTAssertEqual(NoteDatabase.valueForGroup(byCheck[0].option, prop: check, current: .bool(true)), .bool(false))
        XCTAssertEqual(NoteDatabase.valueForGroup(byMulti[1].option, prop: multi, current: .list(["b"])), .list(["b", "a"]))
        XCTAssertEqual(NoteDatabase.valueForGroup(select.options[1], prop: select, current: nil), .text("y"))
        XCTAssertNil(NoteDatabase.valueForGroup(nil, prop: select, current: .text("x")))
        XCTAssertTrue(NoteViewType.table.canGroup && NoteViewType.gallery.canGroup && !NoteViewType.calendar.canGroup)
    }

    // MARK: 表格底部的计算

    func testCalculations() {
        let n = NoteProperty(id: "n", name: "数", type: .number)
        let c = NoteProperty(id: "c", name: "勾", type: .checkbox)
        let d = NoteProperty(id: "d", name: "日", type: .date)
        let m = NoteProperty(id: "m", name: "多", type: .multiSelect, options: [NoteSelectOption(id: "a", name: "A"), NoteSelectOption(id: "b", name: "B")])
        let s = NoteProperty(id: "s", name: "选", type: .select, options: [NoteSelectOption(id: "x", name: "X"), NoteSelectOption(id: "y", name: "Y")])
        let rows = [row("1", "甲", in: "db", ["n": .number(1000), "c": .bool(true), "d": .text("2026-12-01"), "m": .list(["a", "b"]), "s": .text("x")]),
                    row("2", "乙", in: "db", ["n": .number(2500.5), "c": .bool(false), "d": .text("2026-12-11"), "m": .list(["a"]), "s": .text("x")]),
                    row("3", "丙", in: "db", ["c": .bool(true), "s": .text("y")]),
                    row("4", "丁", in: "db", ["n": .number(3), "d": .text("2026-11-30T08:00")])]
        let x = ctx([])
        func calc(_ k: NoteCalculation, _ p: NoteProperty, _ rs: [NotePage]? = nil) -> String? {
            NoteDatabase.calculate(k, prop: p, rows: rs ?? rows, in: x)
        }
        XCTAssertEqual(calc(.countAll, n), "4")
        XCTAssertEqual(calc(.countValues, n), "3")
        XCTAssertEqual(calc(.countEmpty, n), "1")
        XCTAssertEqual(calc(.percentEmpty, n), "25%")
        XCTAssertEqual(calc(.percentNotEmpty, n), "75%")
        XCTAssertEqual(calc(.countValues, m), "3")      // 多选按项数
        XCTAssertEqual(calc(.countUnique, m), "2")
        XCTAssertEqual(calc(.countUnique, s), "2")
        XCTAssertEqual(calc(.sum, n), "3503.5")
        var thousands = n
        thousands.format = .thousands
        XCTAssertEqual(calc(.sum, thousands), "3,503.5")
        XCTAssertEqual(calc(.average, n), "1167.83")   // 平均数最多两位小数
        XCTAssertEqual(calc(.median, n), "1000")
        XCTAssertEqual(calc(.min, n), "3")
        XCTAssertEqual(calc(.max, n), "2500.5")
        XCTAssertEqual(calc(.range, n), "2497.5")
        XCTAssertEqual(calc(.checked, c), "2")
        XCTAssertEqual(calc(.unchecked, c), "2")
        XCTAssertEqual(calc(.percentChecked, c), "50%")
        XCTAssertEqual(calc(.percentUnchecked, c, Array(rows.prefix(3))), "33.3%")
        XCTAssertEqual(calc(.earliest, d), "2026-11-30 08:00")
        XCTAssertEqual(calc(.latest, d), "2026-12-11")
        XCTAssertEqual(calc(.dateRange, d), "11 天")
        // 没有行、没有数字
        XCTAssertEqual(calc(.sum, n, []), "0")
        XCTAssertNil(calc(.average, n, []))
        XCTAssertNil(calc(.earliest, d, []))
        XCTAssertEqual(calc(.percentEmpty, n, []), "0%")
        // 创建时间、公式也能算
        let ct = NoteProperty(id: "ct", name: "创建", type: .createdTime)
        XCTAssertEqual(calc(.earliest, ct), "2026-12-01 09:00")
        let twice = NoteProperty(id: "f", name: "两倍", type: .formula, formula: #"prop("数") * 2"#)
        let fctx = ctx([database("db", "表", [NoteProperty(id: "title", name: "名", type: .title), n, twice])])
        XCTAssertEqual(NoteDatabase.calculate(.sum, prop: twice, rows: rows, in: fctx), "7007")
        // 每种字段能选的
        XCTAssertEqual(NoteDatabase.calculations(for: c), [.countAll, .checked, .unchecked, .percentChecked, .percentUnchecked])
        XCTAssertTrue(NoteDatabase.calculations(for: n).contains(.median))
        XCTAssertFalse(NoteDatabase.calculations(for: s).contains(.sum))
        XCTAssertTrue(NoteDatabase.calculations(for: ct).contains(.dateRange))
        XCTAssertTrue(NoteDatabase.calculations(for: twice).contains(.sum) && NoteDatabase.calculations(for: twice).contains(.latest))
    }

    // MARK: 新字段的筛选、排序

    func testFiltersAndSortsForNewTypes() {
        let (pages, books, authors) = library()
        let extra = [NoteProperty(id: "mail", name: "邮箱", type: .email), NoteProperty(id: "tel", name: "电话", type: .phone),
                     NoteProperty(id: "ct", name: "创建", type: .createdTime), NoteProperty(id: "et", name: "编辑", type: .editedTime)]
        let schema = authors + extra
        var authorsDB = pages.first { $0.id == "authors" }!
        authorsDB.meta.schema = schema
        var rows = pages.filter { $0.meta.parent == "authors" }
        rows[0].meta.props?["mail"] = .text("xiaoman@example.com")
        rows[1].meta.props?["tel"] = .text("010-5555 0100")
        rows[0].meta.created = date("2026-12-03T09:00")
        rows[1].meta.created = date("2026-12-01T09:00")
        rows[2].meta.created = date("2026-12-02T09:00")
        rows[2].meta.updated = date("2026-12-17T20:00")
        let all = pages.filter { $0.meta.parent != "authors" && $0.id != "authors" } + [authorsDB] + rows
        let c = ctx(all)
        func ids(_ filters: [NoteFilter], sorts: [NoteSort] = []) -> [String] {
            NoteDatabase.query(rows, schema: schema, view: NoteView(name: "t", type: .table, sorts: sorts, filters: filters), in: c).map(\.id)
        }
        XCTAssertEqual(ids([NoteFilter(prop: "mail", op: .contains, value: "EXAMPLE")]), ["a1"])
        XCTAssertEqual(ids([NoteFilter(prop: "tel", op: .isNotEmpty)]), ["a2"])
        XCTAssertEqual(ids([NoteFilter(prop: "ct", op: .before, value: "2026-12-03")]), ["a2", "a3"])
        XCTAssertEqual(ids([NoteFilter(prop: "ct", op: .equals, value: "2026-12-02")]), ["a3"])
        XCTAssertEqual(ids([NoteFilter(prop: "et", op: .after, value: "2026-12-10")]), ["a3"])
        XCTAssertEqual(ids([NoteFilter(prop: "works", op: .contains, value: "书二")]), ["a1", "a2"])
        XCTAssertEqual(ids([NoteFilter(prop: "works", op: .isEmpty)]), ["a3"])
        XCTAssertEqual(ids([NoteFilter(prop: "count", op: .greater, value: "1")]), ["a1"])
        XCTAssertEqual(ids([NoteFilter(prop: "pct", op: .greater, value: "50%")]), ["a1"])
        XCTAssertEqual(ids([NoteFilter(prop: "late", op: .after, value: "2026-12-01")]), ["a1", "a2"])
        XCTAssertEqual(ids([NoteFilter(prop: "show", op: .contains, value: "书一")]), ["a1"])
        XCTAssertEqual(ids([NoteFilter(prop: "avg", op: .isEmpty)]), ["a3"])
        XCTAssertEqual(ids([NoteFilter(prop: "avg", op: .notEquals, value: "8")]), ["a2", "a3"])
        // 排序：创建时间、汇总（空的在最后）、关联的标题
        XCTAssertEqual(ids([], sorts: [NoteSort(prop: "ct")]), ["a2", "a3", "a1"])
        XCTAssertEqual(ids([], sorts: [NoteSort(prop: "et", ascending: false)]), ["a3", "a1", "a2"])
        XCTAssertEqual(ids([], sorts: [NoteSort(prop: "avg", ascending: false)]), ["a1", "a2", "a3"])
        XCTAssertEqual(ids([], sorts: [NoteSort(prop: "avg", ascending: true)]), ["a2", "a1", "a3"])
        XCTAssertEqual(ids([], sorts: [NoteSort(prop: "early", ascending: false)]), ["a2", "a1", "a3"])
        // 搜索：关联的标题、汇总算出来的也能搜到
        XCTAssertEqual(NoteDatabase.query(rows, schema: schema, view: NoteView(name: "t", type: .table), search: "书三", in: c).map(\.id), ["a1"])
        // 公式：按算出来的是什么比；勾选框式的公式能用已勾选
        let fschema = books + [NoteProperty(id: "hi", name: "高分", type: .formula, formula: #"prop("评分") >= 8"#),
                               NoteProperty(id: "lbl", name: "标签文字", type: .formula, formula: #"join(prop("标签"), "/")"#),
                               NoteProperty(id: "due", name: "到期", type: .formula, formula: #"dateAdd(prop("日期"), 7, "days")"#)]
        var booksDB = pages.first { $0.id == "books" }!
        booksDB.meta.schema = fschema
        let bookRows = pages.filter { $0.meta.parent == "books" }
        let bc = ctx(pages.filter { $0.id != "books" } + [booksDB])
        func bids(_ filters: [NoteFilter], sorts: [NoteSort] = []) -> [String] {
            NoteDatabase.query(bookRows, schema: fschema, view: NoteView(name: "t", type: .table, sorts: sorts, filters: filters), in: bc).map(\.id)
        }
        XCTAssertEqual(bids([NoteFilter(prop: "hi", op: .checked)]), ["b1"])
        XCTAssertEqual(bids([NoteFilter(prop: "hi", op: .unchecked)]), ["b2", "b3"])
        XCTAssertEqual(bids([NoteFilter(prop: "nby", op: .greater, value: "1")]), ["b1"])
        XCTAssertEqual(bids([NoteFilter(prop: "nby", op: .equals, value: "0")]), ["b3"])
        XCTAssertEqual(bids([NoteFilter(prop: "lbl", op: .contains, value: "历史")]), ["b2"])
        XCTAssertEqual(bids([NoteFilter(prop: "lbl", op: .equals, value: "科幻")]), ["b1"])
        XCTAssertEqual(bids([NoteFilter(prop: "due", op: .before, value: "2026-12-01")]), ["b1"])
        XCTAssertEqual(bids([NoteFilter(prop: "due", op: .isEmpty)]), ["b3"])
        XCTAssertEqual(bids([NoteFilter(prop: "hi", op: .equals, value: "true")]), ["b1"])
        XCTAssertEqual(bids([], sorts: [NoteSort(prop: "nby", ascending: false)]), ["b1", "b2", "b3"])
        XCTAssertEqual(bids([], sorts: [NoteSort(prop: "due", ascending: false)]), ["b2", "b1", "b3"])
        XCTAssertEqual(bids([], sorts: [NoteSort(prop: "by")]).last, "b3")   // 按关联的标题；没有关联的在最后
        // 筛选值还没填：不筛掉
        XCTAssertEqual(bids([NoteFilter(prop: "nby", op: .greater, value: "")]).count, 3)
    }

    // MARK: 日历

    func testCalendarHelpers() {
        var monday = cal
        monday.firstWeekday = 2
        var sunday = cal
        sunday.firstWeekday = 1
        let december = monday.calendarDaysText(date("2026-12-18"))
        XCTAssertEqual(december.count, 35)
        XCTAssertEqual(december.first, "2026-11-30")    // 12 月 1 日是星期二
        XCTAssertEqual(december.last, "2027-01-03")
        let decSunday = sunday.calendarDaysText(date("2026-12-01"))
        XCTAssertEqual(decSunday.first, "2026-11-29")
        XCTAssertEqual(decSunday.count, 35)
        let february = sunday.calendarDaysText(date("2026-02-10"))   // 2 月 1 日是星期天，28 天：正好四行
        XCTAssertEqual(february.count, 28)
        XCTAssertEqual(february.first, "2026-02-01")
        XCTAssertEqual(monday.calendarDaysText(date("2026-08-05")).count, 42)   // 8 月 1 日是星期六：要六行

        let d = NoteProperty(id: "d", name: "日", type: .date)
        let rows = [row("1", "甲", in: "db", ["d": .text("2026-12-01")]), row("2", "乙", in: "db", ["d": .text("2026-12-01T09:00")]),
                    row("3", "丙", in: "db"), row("4", "丁", in: "db", ["d": .text("坏的")])]
        let c = ctx([])
        let buckets = NoteDatabase.calendarBuckets(rows, by: d, in: c)
        XCTAssertEqual(buckets.days["2026-12-01"]?.map(\.id), ["1", "2"])
        XCTAssertEqual(buckets.undated.map(\.id), ["3", "4"])
        XCTAssertEqual(NoteDatabase.dayKey(rows[0], NoteProperty(id: "ct", name: "创建", type: .createdTime), in: c), "2026-12-01")
        XCTAssertEqual(NoteDatabase.moving("2026-12-17T15:00", to: "2026-12-20"), "2026-12-20T15:00")
        XCTAssertEqual(NoteDatabase.moving("2026-12-17", to: "2026-12-20"), "2026-12-20")
        XCTAssertEqual(NoteDatabase.moving(nil, to: "2026-12-20"), "2026-12-20")
        let schema = [NoteProperty(id: "title", name: "名", type: .title), NoteProperty(id: "ct", name: "创建", type: .createdTime), d,
                      NoteProperty(id: "d2", name: "截止", type: .date)]
        XCTAssertEqual(NoteDatabase.calendarProperty(NoteView(name: "c", type: .calendar), schema: schema)?.id, "d")
        XCTAssertEqual(NoteDatabase.calendarProperty(NoteView(name: "c", type: .calendar, calendarBy: "d2"), schema: schema)?.id, "d2")
        XCTAssertEqual(NoteDatabase.calendarProperty(NoteView(name: "c", type: .calendar, calendarBy: "title"), schema: schema)?.id, "d")
        XCTAssertEqual(NoteDatabase.calendarProperty(NoteView(name: "c", type: .calendar), schema: Array(schema.prefix(2)))?.id, "ct")
    }

    // MARK: 数字的显示

    func testNumberFormats() {
        XCTAssertEqual(NoteDatabase.formatNumber(1234567.891, as: .thousands), "1,234,567.891")
        XCTAssertEqual(NoteDatabase.formatNumber(-1234, as: .thousands), "-1,234")
        XCTAssertEqual(NoteDatabase.formatNumber(999, as: .thousands), "999")
        XCTAssertEqual(NoteDatabase.formatNumber(0.125, as: .percent), "12.5%")
        XCTAssertEqual(NoteDatabase.formatNumber(1234.5, as: .yuan), "¥1,234.50")
        XCTAssertEqual(NoteDatabase.formatNumber(-3, as: .dollar), "-$3.00")
        XCTAssertEqual(NoteDatabase.formatNumber(2.5, as: .plain), "2.5")
        XCTAssertEqual(NoteDatabase.parseNumber("¥1,234.50"), 1234.5)
        XCTAssertEqual(NoteDatabase.parseNumber("12%"), 0.12)
        XCTAssertEqual(NoteDatabase.parseNumber(" $ 7 "), 7)
        XCTAssertNil(NoteDatabase.parseNumber("abc"))
        XCTAssertNil(NoteDatabase.parseNumber(""))
        XCTAssertEqual(NoteDatabase.formatPercent(1.0 / 3), "33.3%")
        var p = NoteProperty(name: "价", type: .number)
        p.format = .yuan
        XCTAssertEqual(NoteDatabase.display(.number(8), p), "¥8.00")
    }

    // MARK: 文件格式

    func testOldFilesLoadAndSaveUnchanged() throws {
        // 上一版写的数据库文件（没有新字段）：读进来再写出去，内容一样，也不多出新的键
        let old = """
        {
          "created" : "2026-12-01T08:00:00Z",
          "id" : "db0001",
          "kind" : "database",
          "order" : 1,
          "schema" : [
            { "id" : "title", "name" : "名称", "type" : "title" },
            { "id" : "st", "name" : "状态", "options" : [ { "color" : "gray", "id" : "o1", "name" : "未开始" } ], "type" : "select" },
            { "id" : "n", "name" : "数", "type" : "number" }
          ],
          "title" : "旧的",
          "updated" : "2026-12-02T08:00:00Z",
          "views" : [
            { "id" : "v1", "name" : "表格", "sorts" : [ { "ascending" : false, "prop" : "n" } ], "type" : "table" },
            { "groupBy" : "st", "hidden" : [ "n" ], "id" : "v2", "name" : "看板", "type" : "board" }
          ]
        }
        """
        let meta = try TaskStore.makeDecoder().decode(NoteMeta.self, from: Data(old.utf8))
        XCTAssertEqual(meta.schema?.map(\.type), [.title, .select, .number])
        XCTAssertNil(meta.schema?[1].options[0].group)
        XCTAssertEqual(meta.views?.map(\.type), [.table, .board])
        XCTAssertTrue(meta.views?[0].calculations.isEmpty == true)
        let again = try TaskStore.makeEncoder().encode(meta)
        let a = try JSONSerialization.jsonObject(with: Data(old.utf8)) as? NSDictionary
        let b = try JSONSerialization.jsonObject(with: again) as? NSDictionary
        XCTAssertEqual(a, b)
        // 整个页面文件也一样
        let page = NotePage(meta: meta)
        XCTAssertEqual(NoteMarkdown.parse(NoteMarkdown.render(page), fallbackID: "x").meta, meta)
    }

    func testNewFieldsRoundTripAndUnknownValuesAreTolerated() throws {
        let schema = [
            NoteProperty(id: "title", name: "名称", type: .title),
            NoteProperty(id: "st", name: "状态", type: .status, options: NoteDatabase.defaultStatusOptions()),
            NoteProperty(id: "rel", name: "关联", type: .relation, target: "other"),
            NoteProperty(id: "ru", name: "汇总", type: .rollup, rollup: NoteRollup(relation: "rel", target: "n", function: .average), format: .thousands),
            NoteProperty(id: "f", name: "公式", type: .formula, formula: #"prop("数") * 2"#, format: .percent),
            NoteProperty(id: "u", name: "编号", type: .uniqueID, prefix: "BUG"),
            NoteProperty(id: "m", name: "邮箱", type: .email), NoteProperty(id: "p", name: "电话", type: .phone),
            NoteProperty(id: "ct", name: "创建", type: .createdTime), NoteProperty(id: "et", name: "编辑", type: .editedTime),
        ]
        let views = [NoteView(id: "v1", name: "日历", type: .calendar, calendarBy: "ct"),
                     NoteView(id: "v2", name: "表", type: .table, groupBy: "st", calculations: ["n": .average, "title": .countAll]),
                     NoteView(id: "v3", name: "列表", type: .list), NoteView(id: "v4", name: "画廊", type: .gallery)]
        let meta = NoteMeta(id: "db2", title: "新的", kind: .database, created: date("2026-12-01T08:00"), schema: schema, views: views)
        let data = try TaskStore.makeEncoder().encode(meta)
        let back = try TaskStore.makeDecoder().decode(NoteMeta.self, from: data)
        XCTAssertEqual(back, meta)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("\"group\" : \"inProgress\""), json)
        XCTAssertTrue(json.contains("\"calculations\""), json)
        // 普通数字、空公式不写多余的键
        let plain = try TaskStore.makeEncoder().encode(NoteProperty(id: "n", name: "数", type: .number, formula: "", format: .plain))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: plain) as? NSDictionary, ["id": "n", "name": "数", "type": "number"])

        // 不认识的（更新的版本写的、手改坏的）：跳过或者用默认的，别的照常
        let weird = """
        {"id": "x", "title": "怪", "kind": "database", "schema": [
          {"id": "a", "name": "甲", "type": "hologram"},
          {"id": "b", "name": "乙", "type": "rollup", "rollup": {"relation": "r", "function": "magic"}},
          {"id": "c", "name": "丙", "type": "status", "options": [{"id": "o", "name": "怪组", "group": "someday"}, {"id": "o2"}]},
          {"id": "d", "name": "丁", "type": "number", "format": "roman"}],
         "views": [{"id": "v", "type": "kanban3d", "calculations": {"a": "countAll", "b": "teleport"}, "calendarBy": 3}]}
        """
        let w = try TaskStore.makeDecoder().decode(NoteMeta.self, from: Data(weird.utf8))
        XCTAssertEqual(w.schema?.map(\.type), [.text, .rollup, .status, .number])
        XCTAssertEqual(w.schema?[1].rollup, NoteRollup(relation: "r", target: "", function: .showOriginal))
        XCTAssertEqual(w.schema?[2].options.map(\.statusGroup), [.todo, .todo])
        XCTAssertEqual(w.schema?[2].options.last?.name, "o2")
        XCTAssertNil(w.schema?[3].format)
        XCTAssertEqual(w.views?.first?.type, .table)
        XCTAssertEqual(w.views?.first?.calculations, ["a": .countAll])
        XCTAssertNil(w.views?.first?.calendarBy)
    }

    // MARK: AI 工具、命令行、导出

    func testMCPAndExportsShowComputedValues() throws {
        let store = NoteStore(directory: dir)
        let authors = try store.create(title: "作者", kind: .database, schema: [NoteProperty(id: "title", name: "姓名", type: .title)])
        let a1 = try store.create(title: "林小满", parent: authors.id)
        _ = try store.create(title: "周远舟", parent: authors.id)
        let schema = [NoteProperty(id: "title", name: "书名", type: .title),
                      NoteProperty(id: "st", name: "状态", type: .status, options: NoteDatabase.defaultStatusOptions()),
                      NoteProperty(id: "by", name: "作者", type: .relation, target: authors.id),
                      NoteProperty(id: "n", name: "页数", type: .number),
                      NoteProperty(id: "f", name: "厚不厚", type: .formula, formula: #"if(prop("页数") > 300, "厚", "薄")"#),
                      NoteProperty(id: "mail", name: "联系", type: .email),
                      NoteProperty(id: "ru", name: "作者数", type: .rollup, rollup: NoteRollup(relation: "by", target: "title", function: .countAll))]
        let books = try store.create(title: "书", kind: .database, schema: schema)
        // 状态按名字找（不分大小写）；新名字加进“未开始”；关联按标题或 id 找
        let r = try NoteEdits.addRow(store, to: books.id, title: "深海来信", properties: [
            "状态": .text("进行中"), "作者": .list(["林小满", a1.id, "周远舟"]), "页数": .number(320), "联系": .text("reader@example.com"),
        ])
        XCTAssertEqual(r.page.meta.props?["st"], .text(schema[1].options[1].id))
        XCTAssertEqual(r.page.meta.props?["by"]?.list?.count, 2)
        let r2 = try NoteEdits.addRow(store, to: books.id, title: "鲸落之后", properties: ["状态": .text("搁置")])
        XCTAssertEqual(r2.createdOptions, ["状态: 搁置"])
        XCTAssertEqual(store.load(books.id)?.meta.schema?[1].options.last?.group, .todo)
        XCTAssertThrowsError(try NoteEdits.addRow(store, to: books.id, title: "x", properties: ["作者": .list(["没有这个人"])])) { e in
            XCTAssertEqual(e as? NoteEdits.Failure, .badValue(property: "作者", type: .relation, value: "没有这个人"))
        }
        XCTAssertThrowsError(try NoteEdits.addRow(store, to: books.id, title: "x", properties: ["厚不厚": .text("厚")]))

        // get_note 的 JSON：关联写标题，公式、汇总写算出来的；字段标出只读、关联的数据库
        let lib = NoteLibrary(pages: store.loadAll())
        let detail = try JSONSerialization.jsonObject(with: JSONEncoder().encode(NoteDetailJSON(lib[books.id]!, in: lib))) as? [String: Any]
        let database = try XCTUnwrap(detail?["database"] as? [String: Any])
        let rows = try XCTUnwrap(database["rows"] as? [[String: Any]])
        let first = try XCTUnwrap(rows.first { $0["title"] as? String == "深海来信" }?["values"] as? [String: Any])
        XCTAssertEqual(first["作者"] as? [String], ["林小满", "周远舟"])
        XCTAssertEqual(first["厚不厚"] as? String, "厚")
        XCTAssertEqual(first["作者数"] as? Double, 2)
        XCTAssertEqual(first["状态"] as? String, "进行中")
        XCTAssertEqual(first["联系"] as? String, "reader@example.com")
        let props = try XCTUnwrap(database["properties"] as? [[String: Any]])
        XCTAssertEqual(props.first { $0["name"] as? String == "厚不厚" }?["readOnly"] as? Bool, true)
        XCTAssertEqual(props.first { $0["name"] as? String == "作者" }?["relatedDatabase"] as? String, authors.id)
        XCTAssertNil(props.first { $0["name"] as? String == "页数" }?["readOnly"])

        // CSV、HTML：显示出来的样子
        let ctx = NoteDatabaseContext(library: lib)
        let csv = NoteCSV.csv(database: lib[books.id]!, rows: NoteExporter.sortedRows(of: lib[books.id]!, library: lib), in: ctx)
        XCTAssertTrue(csv.contains("深海来信,进行中,\"林小满, 周远舟\",320,厚,reader@example.com,2"), csv)
        let html = NoteExporter.html(for: r.page.id, library: lib, store: store)
        XCTAssertTrue(html.contains("mailto:reader@example.com"), html)
        XCTAssertTrue(html.contains("林小满, 周远舟"), html)
        let table = NoteExporter.html(for: books.id, library: lib, store: store)
        XCTAssertTrue(table.contains("<td>厚</td>"), table)
        // Markdown 导出：行的字段、数据库的表格
        let out = dir + "-export"
        defer { try? FileManager.default.removeItem(atPath: out) }
        _ = try NoteExporter.exportMarkdown(pageID: books.id, library: lib, store: store, to: out)
        let files = FileManager.default.enumerator(atPath: out)?.compactMap { $0 as? String } ?? []
        let rowFile = try XCTUnwrap(files.first { $0.hasSuffix("深海来信.md") })
        let rowText = try String(contentsOfFile: out + "/" + rowFile, encoding: .utf8)
        XCTAssertTrue(rowText.contains("作者: 林小满, 周远舟"), rowText)
        XCTAssertTrue(rowText.contains("厚不厚: 厚"), rowText)
    }
}

extension Calendar {
    /// 日历上的一个月，写成 2026-12-17 这样好比较
    func calendarDaysText(_ month: Date) -> [String] {
        NoteDatabase.calendarDays(month: month, calendar: self).map { NoteFormula.dateText($0, time: false, calendar: self) }
    }
}
