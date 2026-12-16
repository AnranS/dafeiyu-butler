import Foundation
import PomeloCore

// `dafeiyu startup`：开机自启项（和 App 里“开机自启”页是同一套）。不带参数只看；enable / disable 才改。

enum StartupCommand {
    static let usage = L("""
      startup [--login]      开机自启项：用户和所有用户的后台项目（LaunchAgents / LaunchDaemons）、是不是被停用了、现在在不在跑；
                             加 --login 连“登录时打开的应用”一起列（通过“系统事件”，第一次会请求“自动化”权限）
      startup disable|enable <标签>   停用 / 启用一个用户的后台项目（~/Library/LaunchAgents，重启后仍然有效；不删文件）
    """)

    struct ListJSON: Encodable {
        let schema = JSONOut.schema
        let items: [StartupItem]
        /// 登录项有没有读（--login），没读到时的原因
        let loginItemsIncluded: Bool
        let loginItemsError: String?
    }

    static func fail(_ message: String, json: Bool) -> Never {
        if json { JSONOut.fail(message) }
        FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
        exit(1)
    }

    static func run(_ args: [String], json: Bool) {
        let args = args.filter { $0 != "--json" }
        switch args.first?.lowercased() {
        case "disable", "enable":
            let enable = args[0].lowercased() == "enable"
            guard let label = args.dropFirst().first else { fail(L("要写后台项目的标签（dafeiyu startup 列表里方括号前面那一串）"), json: json) }
            let items = StartupItems.scanLaunchItems()
            guard let item = items.first(where: { $0.label == label }) else { fail(L("没有找到标签是“\(label)”的后台项目"), json: json) }
            guard item.kind == .userAgent else {
                fail(L("这一项要管理员权限才能改，请到系统设置 › 通用 › 登录项与扩展里关"), json: json)
            }
            if !enable, item.isProtected { fail(L("这是安全软件、VPN、输入法或同步盘的后台项目，不提供停用"), json: json) }
            if let error = StartupItems.setEnabled(item, enable) { fail(error, json: json) }
            if !json { print(enable ? L("已启用：\(label)") : L("已停用：\(label)（重启后也不会自己跑；文件没有动）")) }
            list(login: false, json: json)
        case nil, "list", "--login":
            list(login: args.contains("--login"), json: json)
        default:
            fail(L("不认识的子命令：\(args[0])") + "\n" + usage, json: json)
        }
    }

    static func list(login: Bool, json: Bool) {
        var items = StartupItems.scanLaunchItems()
        var loginError: String?
        if login {
            switch StartupItems.loginItems() {
            case .items(let list): items = list + items
            case .denied(let message): loginError = message.isEmpty ? L("没有读到登录项（需要“自动化”权限）") : message
            }
        }
        if json {
            JSONOut.emit(ListJSON(items: items, loginItemsIncluded: login && loginError == nil, loginItemsError: loginError))
            return
        }
        if let loginError { print(L("登录项没读到：\(loginError)")) }
        for kind in StartupItem.Kind.allCases {
            let group = items.filter { $0.kind == kind }
            guard !group.isEmpty else { continue }
            print("== \(kind.title)\(kind.location.map { "  \($0)" } ?? "")  \(group.count)")
            for i in group {
                var tags = [i.trigger]
                if !i.enabled { tags.append(L("已停用")) }
                if i.running == true { tags.append(L("运行中")) }
                if i.isProtected { tags.append(L("受保护")) }
                let mark = i.enabled ? "●" : "○"
                print("  \(mark) \(i.name)  \(i.kind == .loginItem ? i.path : i.label)  [\(tags.joined(separator: " · "))]")
            }
        }
        if items.isEmpty { print(L("没有开机自启项")) }
    }
}
