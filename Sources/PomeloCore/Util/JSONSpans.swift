import Foundation

/// 只认结构的 JSON 扫描：每个值在原文里占哪一段（UTF-8 字节偏移）。
///
/// 两个地方用：
/// - 改用户的配置文件（~/.claude/settings.json、~/.codex/hooks.json）时只在原文里插入 / 删掉自己那几段，
///   其余字节原样保留。用 JSONSerialization 读出来再写回去会把键重新排序、缩进全改掉，用户自己的钩子看起来也“被改了”；
/// - 钩子命令读智能体交过来的 JSON：PostToolUse 里带着工具的完整输出（读了个大文件就是好几 MB），
///   只要最外层的几个短字段，字符串的内容不用一个个解出来。
///
/// 文件是不是合法的 JSON 先交给 JSONSerialization 判断；这里只负责找位置，宽松一些也没关系
enum JSONSpans {
    struct Member {
        var key: String
        /// 键的左引号在哪
        var keyStart: Int
        var value: Node
    }

    indirect enum Kind {
        case object([Member])
        case array([Node])
        case string
        case other
    }

    struct Node {
        /// [start, end)
        var start: Int
        var end: Int
        var kind: Kind

        var members: [Member]? {
            if case .object(let m) = kind { return m }
            return nil
        }

        var elements: [Node]? {
            if case .array(let e) = kind { return e }
            return nil
        }

        func member(_ key: String) -> Member? { members?.first { $0.key == key } }
    }

    struct Malformed: Error {
        let offset: Int
    }

    static func parse(_ bytes: [UInt8]) throws -> Node {
        var p = Parser(b: bytes)
        p.skipSpace()
        let node = try p.value(depth: 0)
        p.skipSpace()
        guard p.i == bytes.count else { throw Malformed(offset: p.i) }
        return node
    }

    /// 字符串值的内容（node 必须是 .string）；转义交给 JSONSerialization 解
    static func string(_ node: Node, in bytes: [UInt8]) -> String? {
        guard case .string = node.kind else { return nil }
        let slice = bytes[node.start..<node.end]
        // 没有反斜杠的（绝大多数）直接取中间那段，省得再过一遍 JSONSerialization
        if !slice.contains(0x5C) { return String(decoding: slice.dropFirst().dropLast(), as: UTF8.self) }
        return (try? JSONSerialization.jsonObject(with: Data(slice), options: .fragmentsAllowed)) as? String
    }

    /// 一个值解成 Foundation 的对象（只给小的值用）
    static func object(_ node: Node, in bytes: [UInt8]) -> Any? {
        try? JSONSerialization.jsonObject(with: Data(bytes[node.start..<node.end]), options: .fragmentsAllowed)
    }

    private struct Parser {
        let b: [UInt8]
        var i = 0

        mutating func skipSpace() {
            while i < b.count, b[i] == 0x20 || b[i] == 0x0A || b[i] == 0x0D || b[i] == 0x09 { i += 1 }
        }

        mutating func value(depth: Int) throws -> Node {
            // 嵌套太深的不是正常的配置文件，也免得递归把栈用完
            guard depth < 512, i < b.count else { throw Malformed(offset: i) }
            switch b[i] {
            case 0x7B: return try object(depth: depth)
            case 0x5B: return try array(depth: depth)
            case 0x22: return try string()
            default:
                let start = i
                while i < b.count, !isDelimiter(b[i]) { i += 1 }
                guard i > start else { throw Malformed(offset: i) }
                return Node(start: start, end: i, kind: .other)
            }
        }

        func isDelimiter(_ c: UInt8) -> Bool {
            c == 0x2C || c == 0x5D || c == 0x7D || c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 || c == 0x3A
        }

        mutating func string() throws -> Node {
            let start = i
            i += 1
            while i < b.count {
                if b[i] == 0x5C {
                    i += 2
                    continue
                }
                if b[i] == 0x22 {
                    i += 1
                    return Node(start: start, end: i, kind: .string)
                }
                i += 1
            }
            throw Malformed(offset: start)
        }

        mutating func object(depth: Int) throws -> Node {
            let start = i
            i += 1
            var members: [Member] = []
            skipSpace()
            if i < b.count, b[i] == 0x7D {
                i += 1
                return Node(start: start, end: i, kind: .object(members))
            }
            while true {
                skipSpace()
                guard i < b.count, b[i] == 0x22 else { throw Malformed(offset: i) }
                let keyNode = try string()
                let key = JSONSpans.string(keyNode, in: b) ?? ""
                skipSpace()
                guard i < b.count, b[i] == 0x3A else { throw Malformed(offset: i) }
                i += 1
                skipSpace()
                let v = try value(depth: depth + 1)
                members.append(Member(key: key, keyStart: keyNode.start, value: v))
                skipSpace()
                guard i < b.count else { throw Malformed(offset: i) }
                if b[i] == 0x2C {
                    i += 1
                    continue
                }
                guard b[i] == 0x7D else { throw Malformed(offset: i) }
                i += 1
                return Node(start: start, end: i, kind: .object(members))
            }
        }

        mutating func array(depth: Int) throws -> Node {
            let start = i
            i += 1
            var elements: [Node] = []
            skipSpace()
            if i < b.count, b[i] == 0x5D {
                i += 1
                return Node(start: start, end: i, kind: .array(elements))
            }
            while true {
                skipSpace()
                elements.append(try value(depth: depth + 1))
                skipSpace()
                guard i < b.count else { throw Malformed(offset: i) }
                if b[i] == 0x2C {
                    i += 1
                    continue
                }
                guard b[i] == 0x5D else { throw Malformed(offset: i) }
                i += 1
                return Node(start: start, end: i, kind: .array(elements))
            }
        }
    }
}
