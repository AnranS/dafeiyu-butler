import Foundation
import UniformTypeIdentifiers

// 页面之间的链接（提到一个页面、反向链接）、附件、目录用的几个小工具

// MARK: - 提到页面

/// 正文里提到别的页面：写成普通的 Markdown 链接 [标题](notes://<页面 id>)，编辑器里显示成页面的图标 + 标题。
/// 页面改名时，字还是旧标题的链接换成新标题（自己改过字的链接不动，见 relabel）
public enum NoteMentions {
    private static let mentionRE = try! NSRegularExpression(pattern: #"\[([^\]]*)\]\(notes://([A-Za-z0-9_-]{1,64})\)"#)

    /// 提到一个页面的写法
    public static func link(id: String, title: String) -> String {
        "[" + label(title) + "](notes://" + id + ")"
    }

    /// 链接里的字：去掉方括号，换行换成空格；空的写“无标题”
    public static func label(_ title: String) -> String {
        let t = title.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "")
            .replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? L("无标题") : t
    }

    /// 文字里可能有提到页面的链接（先用这个快速排除，再用正则）
    static func mayContain(_ text: String) -> Bool {
        var t = text
        return t.withUTF8 { b in
            guard let base = b.baseAddress, b.count >= 10 else { return false }
            return "](notes://".withCString { memmem(base, b.count, $0, 10) != nil }
        }
    }

    /// 文字里提到的页面 id（按出现的先后，可能重复）
    public static func targets(in text: String) -> [String] {
        guard mayContain(text) else { return [] }
        let ns = text as NSString
        return mentionRE.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 2)) }
    }

    /// 这些块里提到的页面（代码块里的不算）
    public static func targets(in blocks: [NoteBlock]) -> Set<String> {
        var out = Set<String>()
        for b in blocks where b.kind != .code && b.kind != .page {
            for id in targets(in: b.text) { out.insert(id) }
        }
        return out
    }

    /// 页面改名：指向 id、字还是旧标题的链接换成新标题。没有要换的返回 nil
    public static func relabel(_ text: String, id: String, from oldTitle: String, to newTitle: String) -> String? {
        guard mayContain(text) else { return nil }
        let old = label(oldTitle), new = label(newTitle)
        guard old != new else { return nil }
        let ns = text as NSString
        var out = text
        var changed = false
        for m in mentionRE.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed()
        where ns.substring(with: m.range(at: 2)) == id && ns.substring(with: m.range(at: 1)) == old {
            out = (out as NSString).replacingCharacters(in: m.range(at: 1), with: new)
            changed = true
        }
        return changed ? out : nil
    }

    /// 块里的每个提到 id 的链接：字还是旧标题的换成新标题。返回改了几块
    @discardableResult
    public static func relabel(_ blocks: inout [NoteBlock], id: String, from oldTitle: String, to newTitle: String) -> Int {
        var n = 0
        for i in blocks.indices where blocks[i].kind != .code {
            if let t = relabel(blocks[i].text, id: id, from: oldTitle, to: newTitle) {
                blocks[i].text = t
                n += 1
            }
        }
        return n
    }

    /// 反向链接的摘要：页面里第一块提到 id 的字（去掉记号）
    public static func snippet(in page: NotePage, mentioning id: String, limit: Int = 120) -> String {
        for b in page.blocks where b.kind != .code && targets(in: b.text).contains(id) {
            let plain = (b.plainText ?? "").replacingOccurrences(of: "\n", with: " ")
            return plain.count > limit ? String(plain.prefix(limit)) + "…" : plain
        }
        return ""
    }
}

// MARK: - 附件

/// 附件块的文件：名字、大小，能不能直接打开
public enum NoteAttachment {
    /// 路径里的文件名（链接里的 %20 这种先解开）
    public static func name(_ link: String) -> String {
        let decoded = link.removingPercentEncoding ?? link
        return (decoded as NSString).lastPathComponent
    }

    /// 文件大小（不是普通文件的返回 nil；符号链接不跟）
    public static func size(_ path: String) -> Int64? {
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
        return Int64(st.st_size)
    }

    /// “1.2 MB” 这样的大小
    public static func formattedSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// 会执行东西的文件：App、脚本、安装包、磁盘映像、自动操作、描述文件……只在访达里显示，不直接打开
    static let runnableExtensions: Set<String> = [
        "app", "command", "sh", "bash", "zsh", "csh", "tcsh", "ksh", "fish", "tool", "pkg", "mpkg", "dmg", "sparseimage",
        "sparsebundle", "terminal", "workflow", "scpt", "scptd", "applescript", "action", "osax", "jar", "py", "pyw", "pyc",
        "pl", "rb", "php", "tcl", "lua", "webloc", "inetloc", "fileloc", "url", "prefpane", "saver", "kext", "plugin", "bundle",
        "framework", "xpc", "appex", "mdimporter", "qlgenerator", "shortcut", "mobileconfig", "exe", "msi", "bat", "cmd", "com",
        "ps1", "vbs", "jnlp", "desktop", "run", "bin", "dylib", "so", "cgi", "service", "wflow", "inputplugin", "xpi", "crx",
    ]

    /// 能不能用默认的 App 直接打开（不能的只在访达里显示）：要是普通文件，不能有可执行权限，不能是 App、脚本、安装包这类
    public static func canOpenDirectly(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return false }
        if st.st_mode & 0o111 != 0 { return false }
        let ext = (path as NSString).pathExtension.lowercased()
        if runnableExtensions.contains(ext) { return false }
        if let type = UTType(filenameExtension: ext), runnableTypes.contains(where: { type.conforms(to: $0) }) { return false }
        return true
    }

    static let runnableTypes: [UTType] = [UTType.executable, .script, .application, .applicationBundle, .unixExecutable, .shellScript,
                                          .diskImage, .systemPreferencesPane, .applicationExtension, .pluginBundle]
        + [UTType("com.apple.installer-package-archive")].compactMap { $0 }
}

// MARK: - 块的颜色

extension NoteBlockColor {
    /// Notion 的配色（六位十六进制，不带 #）：字的颜色或背景色，浅色 / 深色界面各一套。导出的 HTML、PDF 用浅色的
    public func hex(dark: Bool = false) -> String {
        let table = background ? Self.backgrounds : Self.texts
        let pair = table[color] ?? table[.gray] ?? ("787774", "9B9B9B")
        return dark ? pair.dark : pair.light
    }

    static let texts: [NoteColor: (light: String, dark: String)] = [
        .gray: ("787774", "9B9B9B"), .brown: ("9F6B53", "BA856F"), .orange: ("D9730D", "C77D48"),
        .yellow: ("CB912F", "CA9849"), .green: ("448361", "529E72"), .blue: ("337EA9", "5E87C9"),
        .purple: ("9065B0", "9D68D3"), .pink: ("C14C8A", "D15796"), .red: ("D44C47", "DF5452"),
    ]

    static let backgrounds: [NoteColor: (light: String, dark: String)] = [
        .gray: ("F1F1EF", "2F2F2F"), .brown: ("F4EEEE", "4A3228"), .orange: ("FBECDD", "5C3B23"),
        .yellow: ("FBF3DB", "564328"), .green: ("EDF3EC", "243D30"), .blue: ("E7F3F8", "143A4E"),
        .purple: ("F6F3F9", "3C2D49"), .pink: ("FCF1F6", "4E2C3C"), .red: ("FDEBEC", "522E2A"),
    ]
}

// MARK: - 目录

/// 目录块列出来的一个标题
public struct NoteHeading: Equatable, Sendable {
    public var id: String
    /// 1、2、3
    public var level: Int
    /// 去掉了行内记号的字
    public var text: String
}

public enum NoteOutline {
    /// 页面里的标题（按先后；空的标题不列）
    public static func headings(_ blocks: [NoteBlock]) -> [NoteHeading] {
        blocks.compactMap { b in
            guard b.kind.isHeading else { return nil }
            let t = NoteInline.plain(b.text).replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? nil : NoteHeading(id: b.id, level: b.kind.headingLevel, text: t)
        }
    }
}
