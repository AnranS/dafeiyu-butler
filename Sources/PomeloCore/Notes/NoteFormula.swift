import Foundation

/// 数据库的公式：表达式 → 一串词 → 语法树 → 按一行的值算出结果。纯函数，不碰文件
///
/// 写法和 Notion 的差不多：数字、"文字"、true / false、[列表]；+ - * / % ^，比较（== != < <= > >=），
/// and or not（也认 && || !），括号，条件 ? 是 : 否；函数见 `arity`，比如 prop("字段名")、if、ifs、empty、length、
/// dateAdd……，也可以写成 prop("名字").lower() 这种。中文输入法打出来的（）， ：也认。
///
/// 出错不抛给界面：算出来就是一个 `.error` 值（界面上灰着显示原因）。表达式最长 4000 个字，
/// 括号最多套 48 层、语法树最多 100 层（太深的在后台线程上算会把栈用光）
public enum NoteFormula {
    public static let maxLength = 4000
    static let maxNesting = 48
    static let maxHeight = 100

    // MARK: 值

    public enum Value: Equatable, Sendable {
        case number(Double)
        case text(String)
        case bool(Bool)
        /// 日期；time：带不带时分
        case date(Date, time: Bool)
        case list([Value])
        /// 空（字段没填）
        case empty
        /// 算不出来：原因
        case error(String)

        public var errorMessage: String? { if case .error(let m) = self { return m } else { return nil } }
        public var isError: Bool { errorMessage != nil }
    }

    // MARK: 词

    public enum Token: Equatable, Sendable {
        case number(Double)
        case string(String)
        case name(String)
        case symbol(String)
    }

    public struct Lexeme: Equatable, Sendable {
        public var token: Token
        /// 在表达式里是第几个字（从 0 数）
        public var offset: Int
    }

    public struct ParseError: Error, Equatable, Sendable, CustomStringConvertible {
        public var message: String
        public var offset: Int
        public var description: String { message }
    }

    /// 中文输入法打出来的符号换成半角的
    static let fullWidth: [Character: String] = ["（": "(", "）": ")", "，": ",", "：": ":", "？": "?", "！": "!",  // l10n:keep 全角符号
                                                 "≠": "!=", "≤": "<=", "≥": ">=", "＝": "=", "＋": "+", "－": "-",  // l10n:keep 全角符号
                                                 "×": "*", "÷": "/", "［": "[", "］": "]"]  // l10n:keep 全角符号
    static let twoChar: Set<String> = ["==", "!=", "<=", ">=", "&&", "||"]
    static let oneChar: Set<Character> = ["+", "-", "*", "/", "%", "^", "<", ">", "=", "!", "(", ")", ",", ".", "[", "]", "?", ":"]
    /// 引号：开头的 → 结尾的
    static let quotes: [Character: Character] = ["\"": "\"", "'": "'", "“": "”", "‘": "’", "「": "」"]  // l10n:keep 引号

    /// 表达式 → 一串词
    public static func tokenize(_ text: String) throws -> [Lexeme] {
        guard text.count <= maxLength else { throw ParseError(message: L("公式太长了（最多 \(maxLength) 个字）"), offset: 0) }
        let chars = Array(text)
        var out: [Lexeme] = []
        var i = 0
        func digit(_ k: Int) -> Bool { k < chars.count && chars[k].isASCII && chars[k].isNumber }
        while i < chars.count {
            let c = chars[i]
            let start = i
            if c.isWhitespace {
                i += 1
                continue
            }
            // 数字：12、3.5、.5、1e3
            if digit(i) || (c == "." && digit(i + 1)) {
                var j = i
                while digit(j) { j += 1 }
                if j < chars.count, chars[j] == ".", digit(j + 1) || !digit(i) {
                    j += 1
                    while digit(j) { j += 1 }
                }
                if j < chars.count, chars[j] == "e" || chars[j] == "E" {
                    var k = j + 1
                    if k < chars.count, chars[k] == "+" || chars[k] == "-" { k += 1 }
                    if digit(k) {
                        while digit(k) { k += 1 }
                        j = k
                    }
                }
                guard let n = Double(String(chars[i..<j])) else { throw ParseError(message: L("“\(String(chars[i..<j]))”不是数字"), offset: i) }
                out.append(Lexeme(token: .number(n), offset: start))
                i = j
                continue
            }
            // 文字：成对的引号；\" \\ \n \t 是转义
            if let close = quotes[c] {
                var s = ""
                var j = i + 1
                var closed = false
                while j < chars.count {
                    let d = chars[j]
                    if d == close {
                        closed = true
                        j += 1
                        break
                    }
                    if d == "\\", j + 1 < chars.count {
                        let e = chars[j + 1]
                        s.append(e == "n" ? "\n" : e == "t" ? "\t" : e)
                        j += 2
                        continue
                    }
                    s.append(d)
                    j += 1
                }
                guard closed else { throw ParseError(message: L("文字少了结尾的引号"), offset: start) }
                out.append(Lexeme(token: .string(s), offset: start))
                i = j
                continue
            }
            // 名字：函数名、true、and……（中文也收下，解析时提示要写成 prop("…")）
            if c.isLetter || c == "_" {
                var j = i
                while j < chars.count, chars[j].isLetter || chars[j] == "_" || (chars[j].isASCII && chars[j].isNumber) { j += 1 }
                out.append(Lexeme(token: .name(String(chars[i..<j])), offset: start))
                i = j
                continue
            }
            if i + 1 < chars.count, twoChar.contains(String([c, chars[i + 1]])) {
                out.append(Lexeme(token: .symbol(String([c, chars[i + 1]])), offset: start))
                i += 2
                continue
            }
            if let s = fullWidth[c] {
                out.append(Lexeme(token: .symbol(s), offset: start))
                i += 1
                continue
            }
            if oneChar.contains(c) {
                out.append(Lexeme(token: .symbol(String(c)), offset: start))
                i += 1
                continue
            }
            throw ParseError(message: L("看不懂“\(String(c))”"), offset: start)
        }
        return out
    }

    // MARK: 语法树

    public indirect enum Expr: Equatable, Sendable {
        case literal(Value)
        case list([Expr])
        /// "-"、"not"
        case unary(String, Expr)
        /// "+" "-" "*" "/" "%" "^" "==" "!=" "<" "<=" ">" ">=" "and" "or"
        case binary(String, Expr, Expr)
        case ternary(Expr, Expr, Expr)
        /// 函数名是小写的
        case call(String, [Expr])
    }

    /// 函数：小写的名字 → 最少、最多几个参数（nil 是不限）
    static let arity: [String: (min: Int, max: Int?)] = [
        "prop": (1, 1), "if": (3, 3), "ifs": (2, nil), "empty": (1, 1), "length": (1, 1), "contains": (2, 2),
        "replace": (3, 3), "replaceall": (3, 3), "lower": (1, 1), "upper": (1, 1), "trim": (1, 1), "concat": (1, nil),
        "join": (1, nil), "slice": (2, 3), "split": (2, 2), "test": (2, 2), "tonumber": (1, 1), "format": (1, 1),
        "round": (1, 2), "floor": (1, 1), "ceil": (1, 1), "abs": (1, 1), "sqrt": (1, 1), "pow": (2, 2),
        "min": (1, nil), "max": (1, nil), "sum": (1, nil),
        "now": (0, 0), "today": (0, 0), "dateadd": (3, 3), "datesubtract": (3, 3), "datebetween": (3, 3), "formatdate": (2, 2),
        "year": (1, 1), "month": (1, 1), "day": (1, 1), "date": (1, 1), "weekday": (1, 1), "hour": (1, 1), "minute": (1, 1),
        "first": (1, 1), "last": (1, 1), "at": (2, 2), "sort": (1, 1), "reverse": (1, 1), "unique": (1, 1),
    ]

    /// 表达式 → 语法树（写错了抛 ParseError）
    public static func parse(_ text: String) throws -> Expr {
        let lexemes = try tokenize(text)
        guard !lexemes.isEmpty else { throw ParseError(message: L("公式是空的"), offset: 0) }
        var p = Parser(lexemes: lexemes)
        let node = try p.expression()
        if p.i < lexemes.count {
            throw ParseError(message: L("“\(describe(lexemes[p.i].token))”这里多出来了"), offset: lexemes[p.i].offset)
        }
        return node.expr
    }

    static func describe(_ t: Token) -> String {
        switch t {
        case .number(let n): return NoteDatabase.formatNumber(n)
        case .string(let s): return "\"" + s + "\""
        case .name(let n): return n
        case .symbol(let s): return s
        }
    }

    struct Node {
        var expr: Expr
        /// 语法树有几层
        var height: Int
    }

    /// 从低到高：? :、or、and、not、比较、+ -、* / %、负号、^、.方法()、数字 / 文字 / 函数 / 括号
    struct Parser {
        let lexemes: [Lexeme]
        var i = 0
        var nesting = 0

        var current: Token? { i < lexemes.count ? lexemes[i].token : nil }
        var offset: Int { i < lexemes.count ? lexemes[i].offset : (lexemes.last.map { $0.offset + 1 } ?? 0) }

        func error(_ message: String) -> ParseError { ParseError(message: message, offset: offset) }

        mutating func accept(_ s: String) -> Bool {
            guard current == .symbol(s) else { return false }
            i += 1
            return true
        }

        mutating func acceptWord(_ w: String) -> Bool {
            guard case .name(let n)? = current, n.lowercased() == w else { return false }
            i += 1
            return true
        }

        mutating func expect(_ s: String) throws {
            guard accept(s) else {
                throw error(current == nil ? L("公式没写完：少了“\(s)”") : L("“\(describe(current!))”前面少了“\(s)”"))
            }
        }

        mutating func enter() throws {
            nesting += 1
            if nesting > NoteFormula.maxNesting { throw error(L("括号套得太深了")) }
        }

        func node(_ e: Expr, _ parts: [Node]) throws -> Node {
            let h = (parts.map(\.height).max() ?? 0) + 1
            guard h <= NoteFormula.maxHeight else { throw error(L("公式太长了，拆成几个字段吧")) }
            return Node(expr: e, height: h)
        }

        mutating func expression() throws -> Node {
            try enter()
            defer { nesting -= 1 }
            let cond = try or()
            guard accept("?") else { return cond }
            let a = try expression()
            try expect(":")
            let b = try expression()
            return try node(.ternary(cond.expr, a.expr, b.expr), [cond, a, b])
        }

        mutating func or() throws -> Node {
            var l = try and()
            while accept("||") || acceptWord("or") {
                let r = try and()
                l = try node(.binary("or", l.expr, r.expr), [l, r])
            }
            return l
        }

        mutating func and() throws -> Node {
            var l = try not()
            while accept("&&") || acceptWord("and") {
                let r = try not()
                l = try node(.binary("and", l.expr, r.expr), [l, r])
            }
            return l
        }

        mutating func not() throws -> Node {
            guard accept("!") || acceptWord("not") else { return try comparison() }
            try enter()
            defer { nesting -= 1 }
            let x = try not()
            return try node(.unary("not", x.expr), [x])
        }

        mutating func comparison() throws -> Node {
            var l = try additive()
            while true {
                var op: String?
                for s in ["==", "!=", "<=", ">=", "<", ">"] where accept(s) {
                    op = s
                    break
                }
                if op == nil, accept("=") { op = "==" }
                guard let op else { return l }
                let r = try additive()
                l = try node(.binary(op, l.expr, r.expr), [l, r])
            }
        }

        mutating func additive() throws -> Node {
            var l = try multiplicative()
            while true {
                let op = accept("+") ? "+" : accept("-") ? "-" : nil
                guard let op else { return l }
                let r = try multiplicative()
                l = try node(.binary(op, l.expr, r.expr), [l, r])
            }
        }

        mutating func multiplicative() throws -> Node {
            var l = try unary()
            while true {
                let op = accept("*") ? "*" : accept("/") ? "/" : accept("%") ? "%" : nil
                guard let op else { return l }
                let r = try unary()
                l = try node(.binary(op, l.expr, r.expr), [l, r])
            }
        }

        mutating func unary() throws -> Node {
            if accept("-") {
                try enter()
                defer { nesting -= 1 }
                let x = try unary()
                // 负数直接折成一个数（-3 不多占一层）
                if case .literal(.number(let n)) = x.expr { return Node(expr: .literal(.number(-n)), height: x.height) }
                return try node(.unary("-", x.expr), [x])
            }
            if accept("+") {
                try enter()
                defer { nesting -= 1 }
                return try unary()
            }
            return try power()
        }

        mutating func power() throws -> Node {
            let base = try postfix()
            guard accept("^") else { return base }
            try enter()
            defer { nesting -= 1 }
            let exponent = try unary()   // 右结合：2^3^2 = 2^(3^2)；指数可以是负的
            return try node(.binary("^", base.expr, exponent.expr), [base, exponent])
        }

        /// prop("名字").lower()、[1, 2].length 这种：前面的值当第一个参数
        mutating func postfix() throws -> Node {
            var x = try primary()
            while accept(".") {
                guard case .name(let n)? = current else { throw error(L("“.”后面要跟函数名")) }
                i += 1
                var args = [x]
                if accept("(") { args += try arguments(closing: ")") }
                x = try call(n, args)
            }
            return x
        }

        mutating func primary() throws -> Node {
            guard let t = current else { throw error(L("公式没写完")) }
            switch t {
            case .number(let n):
                i += 1
                return Node(expr: .literal(.number(n)), height: 1)
            case .string(let s):
                i += 1
                return Node(expr: .literal(.text(s)), height: 1)
            case .symbol("("):
                i += 1
                let x = try expression()
                try expect(")")
                return x
            case .symbol("["):
                i += 1
                let items = try arguments(closing: "]")
                return try node(.list(items.map(\.expr)), items)
            case .name(let n):
                i += 1
                if accept("(") { return try call(n, try arguments(closing: ")")) }
                switch n.lowercased() {
                case "true": return Node(expr: .literal(.bool(true)), height: 1)
                case "false": return Node(expr: .literal(.bool(false)), height: 1)
                case "pi": return Node(expr: .literal(.number(Double.pi)), height: 1)
                case "e": return Node(expr: .literal(.number(M_E)), height: 1)
                default:
                    i -= 1
                    throw error(L("不认识“\(n)”：字段要写成 prop(\"\(n)\")"))
                }
            case .symbol(let s):
                throw error(L("“\(s)”前面少了东西"))
            }
        }

        mutating func arguments(closing: String) throws -> [Node] {
            var out: [Node] = []
            if accept(closing) { return out }
            repeat {
                out.append(try expression())
            } while accept(",")
            try expect(closing)
            return out
        }

        func call(_ name: String, _ args: [Node]) throws -> Node {
            let key = name.lowercased()
            guard let a = NoteFormula.arity[key] else { throw error(L("没有“\(name)”这个函数")) }
            if args.count < a.min || a.max.map({ args.count > $0 }) == true {
                let want = a.max == a.min ? "\(a.min)" : a.max.map { "\(a.min)–\($0)" } ?? L("至少 \(a.min)")
                throw error(L("\(name) 要 \(want) 个参数，这里有 \(args.count) 个"))
            }
            return try node(.call(key, args.map(\.expr)), args)
        }
    }

    // MARK: 算

    /// 算的时候要的东西：现在的时间、日历（年月日按哪个时区算），按字段名取这一行的值
    public struct Environment {
        public var now: Date
        public var calendar: Calendar
        /// 字段名 → 这一行的值；没有这个字段时返回 .error
        public var prop: (String) -> Value

        public init(now: Date = Date(), calendar: Calendar = NoteFormula.defaultCalendar,
                    prop: @escaping (String) -> Value = { name in .error(L("没有“\(name)”这个字段")) }) {
            self.now = now
            self.calendar = calendar
            self.prop = prop
        }
    }

    /// 公历、本机时区（年月日都按这个算；系统换成别的历法时 year() 也还是公历年）
    public static var defaultCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        c.locale = .current
        c.firstWeekday = Calendar.current.firstWeekday
        return c
    }

    public static func evaluate(_ expr: Expr, in env: Environment) -> Value {
        do {
            return try Evaluator(env: env).run(expr)
        } catch let f as Evaluator.Failure {
            return f.value
        } catch {
            return .error("\(error)")
        }
    }

    /// 直接算一段表达式（写错了返回错误值）
    public static func evaluate(_ text: String, in env: Environment) -> Value {
        do {
            return evaluate(try parse(text), in: env)
        } catch let e as ParseError {
            return .error(e.message)
        } catch {
            return .error("\(error)")
        }
    }

    // MARK: 显示

    /// 值 → 文字（format()、文字拼接、表格里显示）。真假值写 true / false（和 Notion 一样），日期写 2026-12-17 或 2026-12-17 15:00
    public static func text(_ v: Value, calendar: Calendar = defaultCalendar) -> String {
        switch v {
        case .number(let n): return NoteDatabase.formatNumber(n)
        case .text(let s): return s
        case .bool(let b): return b ? "true" : "false"
        case .date(let d, let time): return dateText(d, time: time, calendar: calendar)
        case .list(let l): return l.map { text($0, calendar: calendar) }.joined(separator: ", ")
        case .empty: return ""
        case .error(let m): return m
        }
    }

    /// 2026-12-17 或 2026-12-17 15:00；separator 换成 "T" 就是存的写法
    public static func dateText(_ d: Date, time: Bool, calendar: Calendar = defaultCalendar, separator: String = " ") -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        var s = String(format: "%04ld-%02ld-%02ld", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        if time { s += separator + String(format: "%02ld:%02ld", c.hour ?? 0, c.minute ?? 0) }
        return s
    }

    /// 空的：没填、空文字、空列表；和 Notion 一样，0 和 false 也算（empty() 用）
    public static func isEmpty(_ v: Value) -> Bool {
        switch v {
        case .empty: return true
        case .text(let s): return s.isEmpty
        case .list(let l): return l.isEmpty
        case .number(let n): return n == 0
        case .bool(let b): return !b
        case .date, .error: return false
        }
    }

    static func typeName(_ v: Value) -> String {
        switch v {
        case .number: return L("数字")
        case .text: return L("文字")
        case .bool: return L("真假值")
        case .date: return L("日期")
        case .list: return L("列表")
        case .empty: return L("空值")
        case .error: return L("错误")
        }
    }

    /// 时间单位：英文（Notion 的写法，单复数都行）、中文都认 → 日历的单位和倍数（季度是 3 个月，周是 7 天）
    static func unit(_ s: String) -> (component: Calendar.Component, times: Int)? {
        switch s.trimmingCharacters(in: .whitespaces).lowercased() {
        case "years", "year", "y", "年": return (.year, 1)  // l10n:keep 识别的单位
        case "quarters", "quarter", "q", "季度", "季": return (.month, 3)  // l10n:keep 识别的单位
        case "months", "month", "月", "个月": return (.month, 1)  // l10n:keep 识别的单位
        case "weeks", "week", "w", "周", "星期", "礼拜": return (.day, 7)  // l10n:keep 识别的单位
        case "days", "day", "d", "天", "日": return (.day, 1)  // l10n:keep 识别的单位
        case "hours", "hour", "h", "小时", "时": return (.hour, 1)  // l10n:keep 识别的单位
        case "minutes", "minute", "min", "分钟", "分": return (.minute, 1)  // l10n:keep 识别的单位
        default: return nil
        }
    }

    /// formatDate 的格式：和 Notion（Moment.js）一样的写法，YYYY MM DD HH mm……；[方括号] 里的原样写
    static func formatDate(_ d: Date, _ pattern: String, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: d)
        let f = DateFormatter()
        f.calendar = calendar
        f.locale = calendar.locale ?? .current
        let month = c.month ?? 1, weekday = c.weekday ?? 1, hour = c.hour ?? 0
        func two(_ n: Int) -> String { String(format: "%02ld", n) }
        func ordinal(_ n: Int) -> String {
            let suffix = (11...13).contains(n % 100) ? "th" : n % 10 == 1 ? "st" : n % 10 == 2 ? "nd" : n % 10 == 3 ? "rd" : "th"
            return "\(n)\(suffix)"
        }
        let tokens: [(String, () -> String)] = [
            ("YYYY", { String(format: "%04ld", c.year ?? 0) }), ("MMMM", { f.standaloneMonthSymbols[month - 1] }),
            ("dddd", { f.weekdaySymbols[weekday - 1] }), ("MMM", { f.shortStandaloneMonthSymbols[month - 1] }),
            ("ddd", { f.shortWeekdaySymbols[weekday - 1] }), ("YY", { two((c.year ?? 0) % 100) }), ("MM", { two(month) }),
            ("DD", { two(c.day ?? 1) }), ("Do", { ordinal(c.day ?? 1) }), ("HH", { two(hour) }), ("hh", { two(hour % 12 == 0 ? 12 : hour % 12) }),
            ("mm", { two(c.minute ?? 0) }), ("ss", { two(c.second ?? 0) }), ("M", { "\(month)" }), ("D", { "\(c.day ?? 1)" }),
            ("H", { "\(hour)" }), ("h", { "\(hour % 12 == 0 ? 12 : hour % 12)" }), ("m", { "\(c.minute ?? 0)" }),
            ("s", { "\(c.second ?? 0)" }), ("A", { hour < 12 ? "AM" : "PM" }), ("a", { hour < 12 ? "am" : "pm" }),
            ("Q", { "\((month - 1) / 3 + 1)" }),
        ]
        let chars = Array(pattern)
        var out = ""
        var i = 0
        outer: while i < chars.count {
            if chars[i] == "[", let close = chars[i...].firstIndex(of: "]") {
                out += String(chars[(i + 1)..<close])
                i = close + 1
                continue
            }
            for (t, value) in tokens where i + t.count <= chars.count && String(chars[i..<(i + t.count)]) == t {
                out += value()
                i += t.count
                continue outer
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }
}

// MARK: - 求值

extension NoteFormula {
    struct Evaluator {
        let env: Environment

        /// 出错就抛出来，一路带到最外面变成 .error 值
        struct Failure: Error {
            let value: Value
        }

        func fail(_ message: String) -> Failure { Failure(value: .error(message)) }

        func run(_ e: Expr) throws -> Value {
            switch e {
            case .literal(let v):
                return v
            case .list(let items):
                return .list(try items.map { try run($0) })
            case .unary(let op, let x):
                let v = try run(x)
                if op == "not" { return .bool(!(try truth(v, "not"))) }
                switch v {
                case .number(let n): return .number(-n)
                case .empty: return .empty
                default: throw fail(L("负号后面要是数字，这里是\(typeName(v))"))
                }
            case .binary("and", let a, let b):
                guard try truth(try run(a), "and") else { return .bool(false) }
                return .bool(try truth(try run(b), "and"))
            case .binary("or", let a, let b):
                if try truth(try run(a), "or") { return .bool(true) }
                return .bool(try truth(try run(b), "or"))
            case .binary(let op, let a, let b):
                return try binary(op, try run(a), try run(b))
            case .ternary(let c, let a, let b):
                return try run(try truth(try run(c), "?") ? a : b)
            case .call(let name, let args):
                return try call(name, args)
            }
        }

        // MARK: 类型

        /// 条件：真假值；空当假
        func truth(_ v: Value, _ fn: String) throws -> Bool {
            switch v {
            case .bool(let b): return b
            case .empty: return false
            case .error: throw Failure(value: v)
            default: throw fail(L("\(fn) 要的是真假值（true / false），这里是\(typeName(v))"))
            }
        }

        /// 数字；空当 0
        func number(_ v: Value, _ fn: String) throws -> Double {
            switch v {
            case .number(let n): return n
            case .empty: return 0
            case .error: throw Failure(value: v)
            default: throw fail(L("\(fn) 要的是数字，这里是\(typeName(v))"))
            }
        }

        /// 文字：数字、真假值、日期也换成文字
        func string(_ v: Value) throws -> String {
            if case .error = v { throw Failure(value: v) }
            return text(v, calendar: env.calendar)
        }

        /// 日期；空返回 nil
        func date(_ v: Value, _ fn: String) throws -> (Date, Bool)? {
            switch v {
            case .date(let d, let t): return (d, t)
            case .empty: return nil
            case .error: throw Failure(value: v)
            default: throw fail(L("\(fn) 要的是日期，这里是\(typeName(v))"))
            }
        }

        func finite(_ n: Double) throws -> Value {
            guard n.isFinite else { throw fail(L("算出来的数太大了，或者不是一个数")) }
            return .number(n)
        }

        /// 列表摊平成一个个值（min、max、sum 用）
        func flat(_ values: [Value]) -> [Value] {
            values.flatMap { v -> [Value] in if case .list(let l) = v { return flat(l) } else { return [v] } }
        }

        func numbers(_ values: [Value], _ fn: String) throws -> [Double] {
            try flat(values).compactMap { v in
                if case .empty = v { return nil }
                return try number(v, fn)
            }
        }

        // MARK: 运算

        func binary(_ op: String, _ l: Value, _ r: Value) throws -> Value {
            switch op {
            case "+":
                switch (l, r) {
                case (.number(let a), .number(let b)): return try finite(a + b)
                case (.text, _), (_, .text): return .text(try string(l) + string(r))
                case (.list(let a), .list(let b)): return .list(a + b)
                case (.empty, .empty): return .empty
                case (.empty, .number), (.number, .empty): return try finite(try number(l, "+") + number(r, "+"))
                case (.date, _), (_, .date): throw fail(L("日期要用 dateAdd / dateSubtract 加减"))
                default: throw fail(L("“+”两边要都是数字，或者有一边是文字（接起来）"))
                }
            case "-", "*", "/", "%", "^":
                if case .date = l { throw fail(L("日期要用 dateAdd / dateSubtract 加减，相差几天用 dateBetween")) }
                let a = try number(l, op), b = try number(r, op)
                switch op {
                case "-": return try finite(a - b)
                case "*": return try finite(a * b)
                case "/":
                    guard b != 0 else { throw fail(L("不能除以 0")) }
                    return try finite(a / b)
                case "%":
                    guard b != 0 else { throw fail(L("不能除以 0")) }
                    return try finite(a.truncatingRemainder(dividingBy: b))
                default:
                    return try finite(pow(a, b))
                }
            case "==": return .bool(equal(l, r))
            case "!=": return .bool(!equal(l, r))
            default:
                // 有一边是空的：比不了，算不成立
                guard let c = try order(l, r) else { return .bool(false) }
                switch op {
                case "<": return .bool(c < 0)
                case "<=": return .bool(c <= 0)
                case ">": return .bool(c > 0)
                default: return .bool(c >= 0)
                }
            }
        }

        func equal(_ a: Value, _ b: Value) -> Bool {
            switch (a, b) {
            case (.number(let x), .number(let y)): return x == y
            case (.text(let x), .text(let y)): return x == y
            case (.bool(let x), .bool(let y)): return x == y
            case (.date(let x, _), .date(let y, _)): return x == y
            case (.list(let x), .list(let y)): return x.count == y.count && zip(x, y).allSatisfy { equal($0, $1) }
            case (.empty, _): return blank(b)
            case (_, .empty): return blank(a)
            default: return false
            }
        }

        func blank(_ v: Value) -> Bool {
            switch v {
            case .empty: return true
            case .text(let s): return s.isEmpty
            case .list(let l): return l.isEmpty
            default: return false
            }
        }

        /// 比大小：-1、0、1；有一边是空的返回 nil
        func order(_ a: Value, _ b: Value) throws -> Int? {
            func cmp<T: Comparable>(_ x: T, _ y: T) -> Int { x < y ? -1 : x > y ? 1 : 0 }
            switch (a, b) {
            case (.error, _): throw Failure(value: a)
            case (_, .error): throw Failure(value: b)
            case (.empty, _), (_, .empty): return nil
            case (.number(let x), .number(let y)): return cmp(x, y)
            case (.text(let x), .text(let y)): return cmp(x, y)
            case (.date(let x, _), .date(let y, _)): return cmp(x, y)
            case (.bool(let x), .bool(let y)): return cmp(x ? 1 : 0, y ? 1 : 0)
            default: throw fail(L("\(typeName(a))和\(typeName(b))没法比大小"))
            }
        }

        // MARK: 函数

        func call(_ name: String, _ args: [Expr]) throws -> Value {
            // 只算用得到的那一支
            switch name {
            case "if":
                return try run(try truth(try run(args[0]), "if") ? args[1] : args[2])
            case "ifs":
                var k = 0
                while k + 1 < args.count {
                    if try truth(try run(args[k]), "ifs") { return try run(args[k + 1]) }
                    k += 2
                }
                return k < args.count ? try run(args[k]) : .empty
            default:
                break
            }
            let v = try args.map { try run($0) }
            switch name {
            case "prop":
                guard case .text(let n) = v[0] else { throw fail(L("prop 里要写字段名，比如 prop(\"状态\")")) }
                let r = env.prop(n)
                if case .error = r { throw Failure(value: r) }
                return r
            case "empty":
                return .bool(isEmpty(v[0]))
            case "length":
                switch v[0] {
                case .text(let s): return .number(Double(s.count))
                case .list(let l): return .number(Double(l.count))
                case .empty: return .number(0)
                default: throw fail(L("length 要的是文字或列表，这里是\(typeName(v[0]))"))
                }
            case "contains":
                switch v[0] {
                case .list(let l): return .bool(l.contains { equal($0, v[1]) || (try? string($0)) == (try? string(v[1])) })
                case .empty: return .bool(false)
                default: return .bool(try string(v[0]).contains(try string(v[1])))
                }
            case "replace", "replaceall":
                let s = try string(v[0]), pattern = try string(v[1]), template = try string(v[2])
                guard let re = try? NSRegularExpression(pattern: pattern) else { throw fail(L("“\(pattern)”不是有效的正则表达式")) }
                let ns = s as NSString
                if name == "replaceall" {
                    return .text(re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: ns.length), withTemplate: template))
                }
                guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return .text(s) }
                let replacement = re.replacementString(for: m, in: s, offset: 0, template: template)
                return .text(ns.replacingCharacters(in: m.range, with: replacement))
            case "test":
                let s = try string(v[0]), pattern = try string(v[1])
                guard let re = try? NSRegularExpression(pattern: pattern) else { throw fail(L("“\(pattern)”不是有效的正则表达式")) }
                return .bool(re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil)
            case "lower": return .text(try string(v[0]).lowercased())
            case "upper": return .text(try string(v[0]).uppercased())
            case "trim": return .text(try string(v[0]).trimmingCharacters(in: .whitespacesAndNewlines))
            case "concat":
                // 都是列表：接成一个列表；不然当文字接起来
                if v.allSatisfy({ if case .list = $0 { return true } else { return false } }) {
                    return .list(v.flatMap { if case .list(let l) = $0 { return l } else { return [] } })
                }
                return .text(try v.map { try string($0) }.joined())
            case "join":
                if case .list(let l) = v[0] {
                    let sep = v.count > 1 ? try string(v[1]) : ""
                    return .text(try l.map { try string($0) }.joined(separator: sep))
                }
                // 老写法：join(分隔符, a, b, …)
                let sep = try string(v[0])
                return .text(try flat(Array(v.dropFirst())).map { try string($0) }.joined(separator: sep))
            case "slice":
                let start = Int(try number(v[1], "slice")), end = v.count > 2 ? Int(try number(v[2], "slice")) : nil
                func bounds(_ count: Int) -> Range<Int> {
                    func clamp(_ k: Int) -> Int { min(max(k < 0 ? count + k : k, 0), count) }
                    let a = clamp(start), b = clamp(end ?? count)
                    return a < b ? a..<b : a..<a
                }
                switch v[0] {
                case .list(let l): return .list(Array(l[bounds(l.count)]))
                default:
                    let chars = Array(try string(v[0]))
                    return .text(String(chars[bounds(chars.count)]))
                }
            case "split":
                let s = try string(v[0]), sep = try string(v[1])
                let parts = sep.isEmpty ? s.map { String($0) } : s.components(separatedBy: sep)
                return .list(parts.map { .text($0) })
            case "tonumber":
                switch v[0] {
                case .number: return v[0]
                case .text(let s):
                    let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
                    return Double(t).map { .number($0) } ?? .empty
                case .bool(let b): return .number(b ? 1 : 0)
                case .date(let d, _): return .number((d.timeIntervalSince1970 * 1000).rounded())
                case .list, .empty: return .empty
                case .error: throw Failure(value: v[0])
                }
            case "format":
                return .text(try string(v[0]))
            case "round":
                let x = try number(v[0], "round")
                let digits = v.count > 1 ? min(max(Int(try number(v[1], "round")), -12), 12) : 0
                let m = pow(10, Double(digits))
                return try finite((x * m).rounded() / m)
            case "floor": return try finite(Foundation.floor(try number(v[0], "floor")))
            case "ceil": return try finite(Foundation.ceil(try number(v[0], "ceil")))
            case "abs": return try finite(Swift.abs(try number(v[0], "abs")))
            case "sqrt":
                let x = try number(v[0], "sqrt")
                guard x >= 0 else { throw fail(L("负数不能开平方")) }
                return try finite(x.squareRoot())
            case "pow":
                return try finite(Foundation.pow(try number(v[0], "pow"), try number(v[1], "pow")))
            case "min", "max":
                let ns = try numbers(v, name)
                guard let x = name == "min" ? ns.min() : ns.max() else { return .empty }
                return .number(x)
            case "sum":
                return try finite(try numbers(v, "sum").reduce(0, +))
            case "now":
                return .date(env.now, time: true)
            case "today":
                return .date(env.calendar.startOfDay(for: env.now), time: false)
            case "dateadd", "datesubtract":
                guard case let (d, time)? = try date(v[0], name) else { return .empty }
                let n = try number(v[1], name)
                guard let u = unit(try string(v[2])) else { throw fail(L("不认识的时间单位“\(try string(v[2]))”：用 years、months、weeks、days、hours、minutes")) }
                guard abs(n) < 1_000_000 else { throw fail(L("加减的数太大了")) }
                let amount = Int(n.rounded(.towardZero)) * u.times * (name == "datesubtract" ? -1 : 1)
                guard let out = env.calendar.date(byAdding: u.component, value: amount, to: d) else { throw fail(L("算不出这个日期")) }
                return .date(out, time: time || u.component == .hour || u.component == .minute)
            case "datebetween":
                guard case let (a, _)? = try date(v[0], name), case let (b, _)? = try date(v[1], name) else { return .empty }
                guard let u = unit(try string(v[2])) else { throw fail(L("不认识的时间单位“\(try string(v[2]))”：用 years、months、weeks、days、hours、minutes")) }
                let n = env.calendar.dateComponents([u.component], from: b, to: a).value(for: u.component) ?? 0
                return .number(Double(n / u.times))
            case "formatdate":
                guard case let (d, _)? = try date(v[0], name) else { return .empty }
                return .text(formatDate(d, try string(v[1]), calendar: env.calendar))
            case "year", "month", "day", "date", "hour", "minute", "weekday":
                guard case let (d, _)? = try date(v[0], name) else { return .empty }
                let c = env.calendar
                switch name {
                case "year": return .number(Double(c.component(.year, from: d)))
                case "month": return .number(Double(c.component(.month, from: d)))
                case "hour": return .number(Double(c.component(.hour, from: d)))
                case "minute": return .number(Double(c.component(.minute, from: d)))
                // 星期一是 1，星期天是 7
                case "weekday": return .number(Double((c.component(.weekday, from: d) + 5) % 7 + 1))
                default: return .number(Double(c.component(.day, from: d)))
                }
            case "first", "last":
                guard case .list(let l) = v[0] else { throw fail(L("\(name) 要的是列表，这里是\(typeName(v[0]))")) }
                return (name == "first" ? l.first : l.last) ?? .empty
            case "at":
                guard case .list(let l) = v[0] else { throw fail(L("at 要的是列表，这里是\(typeName(v[0]))")) }
                let k = Int(try number(v[1], "at"))
                let idx = k < 0 ? l.count + k : k
                return l.indices.contains(idx) ? l[idx] : .empty
            case "sort", "reverse", "unique":
                guard case .list(let l) = v[0] else { throw fail(L("\(name) 要的是列表，这里是\(typeName(v[0]))")) }
                switch name {
                case "reverse": return .list(l.reversed())
                case "unique":
                    var out: [Value] = []
                    for x in l where !out.contains(where: { equal($0, x) }) { out.append(x) }
                    return .list(out)
                default:
                    return .list(try l.sorted { (try order($0, $1) ?? 0) < 0 })
                }
            default:
                throw fail(L("没有“\(name)”这个函数"))
            }
        }
    }
}
