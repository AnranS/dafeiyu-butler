import Foundation

enum SystemRules {
    // MARK: - 废纸篓

    static func trash(_ ctx: JunkContext) -> [JunkItem] {
        var items: [JunkItem] = []
        // 只删除扫描时已经在废纸篓里的项目（逐项列出）：清理过程中新移入废纸篓的东西不会被一并删除
        let userTrash = ctx.home(".Trash")
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: userTrash) {
            let targets = entries.filter { $0 != ".DS_Store" && $0 != ".localized" }
                .map { CleanTarget(path: Paths.join(userTrash, $0), mode: .item, allowUnlock: true) }
            if !targets.isEmpty {
                items.append(JunkItem(
                    id: "trash.user", category: .trash, title: L("废纸篓"), detail: L("~/.Trash · \(targets.count) 项"),
                    icon: .symbol("trash"), targets: targets,
                    safety: .safe, selectedByDefault: true, note: L("清空后无法恢复")))
            }
        } else if Paths.exists(userTrash) {
            items.append(JunkItem(
                id: "trash.user.finder", category: .trash, title: L("废纸篓"), detail: L("通过访达清空"),
                icon: .symbol("trash"),
                commands: [CommandSpec(executable: "/usr/bin/osascript",
                                       arguments: ["-e", "tell application \"Finder\" to empty trash"])],
                safety: .safe, selectedByDefault: false,
                note: L("未获得完全磁盘访问权限，无法统计大小；勾选后将通过访达清空废纸篓")))
        }
        for vol in Paths.children("/Volumes") {
            let v = Paths.join("/Volumes", vol)
            if Paths.isSymlink(v) { continue }   // “Macintosh HD” 指向 /
            let t = Paths.join(v, ".Trashes/\(ctx.uid)")
            // 外接磁盘上的 .Trashes 可能是不可信的符号链接
            guard Paths.isDirectory(t), !Paths.isSymlink(Paths.join(v, ".Trashes")),
                  let entries = try? FileManager.default.contentsOfDirectory(atPath: t) else { continue }
            let targets = entries.filter { $0 != ".DS_Store" }.map { CleanTarget(path: Paths.join(t, $0), mode: .item, allowUnlock: true) }
            if !targets.isEmpty {
                items.append(JunkItem(
                    id: "trash.volume.\(vol)", category: .trash, title: L("“\(vol)”上的废纸篓"),
                    detail: Paths.display(t), icon: .symbol("externaldrive"), targets: targets,
                    safety: .safe, note: L("外接磁盘上被删除的文件")))
            }
        }
        return items
    }

    // MARK: - iOS 备份

    static func iosBackups(_ ctx: JunkContext) -> [JunkItem] {
        let root = ctx.lib("Application Support/MobileSync/Backup")
        var items: [JunkItem] = []
        for name in Paths.children(root) {
            let dir = Paths.join(root, name)
            guard Paths.isDirectory(dir), !Paths.isSymlink(dir) else { continue }
            let info = NSDictionary(contentsOfFile: Paths.join(dir, "Info.plist"))
            let device = (info?["Device Name"] as? String) ?? (info?["Display Name"] as? String) ?? L("未知设备")
            let date = (info?["Last Backup Date"] as? Date) ?? Paths.modificationDate(dir)
            let product = (info?["Product Name"] as? String) ?? ""
            let version = (info?["Product Version"] as? String).map { " · iOS \($0)" } ?? ""
            items.append(JunkItem(
                id: "iosbackup.\(name)", category: .iosBackups, title: L("\(device) 的备份"),
                detail: L("\(product)\(version) · 备份于 \(DateText.day(date))"),
                icon: .symbol("iphone"), targets: [CleanTarget(path: dir)], safety: .risky,
                note: L("删除后无法再用这个备份恢复设备，请确认 iCloud 或其他位置已有备份")))
        }
        return items
    }

    // MARK: - 邮件

    static func mail(_ ctx: JunkContext) -> [JunkItem] {
        var items: [JunkItem] = []
        let downloads = ctx.contents(["~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads", "~/Library/Mail Downloads"])
        if !downloads.isEmpty {
            items.append(JunkItem(
                id: "mail.downloads", category: .mail, title: L("邮件下载的附件"),
                detail: L("在邮件中打开附件时生成的临时副本"), icon: .app("com.apple.mail"),
                targets: downloads, safety: .safe, bundleIDs: ["com.apple.mail"]))
        }
        var attachDirs: [String] = []
        for v in Paths.children(ctx.lib("Mail")) where v.hasPrefix("V") {
            DirFinder.findDirectories(named: ["Attachments"], under: ctx.lib("Mail/\(v)"), maxDepth: 8,
                                      skipping: ["Messages"], into: &attachDirs)
        }
        if !attachDirs.isEmpty {
            items.append(JunkItem(
                id: "mail.attachments", category: .mail, title: L("邮件附件"),
                detail: L("IMAP / Exchange 账户的附件可在邮件中重新下载"), icon: .app("com.apple.mail"),
                targets: attachDirs.map { CleanTarget(path: $0, mode: .contents) },
                safety: .caution, note: L("POP 账户和“我的 Mac 上”邮箱中的附件是唯一副本，会先移到废纸篓"),
                bundleIDs: ["com.apple.mail"], preferTrash: true))
        }
        return items
    }

    // MARK: - 安装包与固件

    static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "xip", "ipsw", "iso"]

    static func installers(_ ctx: JunkContext) -> [JunkItem] {
        var items: [JunkItem] = []
        let ipsw = ctx.items([
            "~/Library/iTunes/iPhone Software Updates/*.ipsw", "~/Library/iTunes/iPad Software Updates/*.ipsw",
            "~/Library/iTunes/iPod Software Updates/*.ipsw", "~/Library/iTunes/Apple TV Software Updates/*.ipsw",
        ])
        if !ipsw.isEmpty {
            items.append(JunkItem(
                id: "installers.ipsw", category: .installers, title: L("iOS 固件更新文件 (IPSW)"),
                detail: L("访达 / iTunes 更新设备时下载的固件"), icon: .symbol("iphone.and.arrow.forward"),
                targets: ipsw, safety: .safe, note: L("需要时会重新下载")))
        }
        let configurator = ctx.contents(["~/Library/Group Containers/K36BKF7T3D.group.com.apple.configurator/Library/Caches/Assets"])
        if !configurator.isEmpty {
            items.append(JunkItem(
                id: "installers.configurator", category: .installers, title: L("Apple Configurator 固件缓存"),
                icon: .symbol("iphone.and.arrow.forward"), targets: configurator, safety: .safe))
        }

        // 用户目录中的安装包：每个文件一个条目，默认不勾选，删除时移到废纸篓
        // 已挂载的磁盘映像删除后空间不会立即释放，跳过
        let mounted = mountedDiskImages()
        let reader = BulkDirectoryReader()
        for folder in ["Downloads", "Desktop", "Documents"] {
            var found: [(String, BulkEntry)] = []
            collectInstallers(dir: ctx.home(folder), depth: 2, reader: reader, into: &found)
            for (path, e) in found where e.allocatedSize > 1_000_000 && !mounted.contains(path) {
                let ext = (e.name as NSString).pathExtension.lowercased()
                let isBundle = e.kind == .directory
                items.append(JunkItem(
                    id: "installers.file.\(path)", category: .installers, title: e.name,
                    detail: L("\(Paths.display(Paths.parent(path))) · \(DateText.relative(Date(timeIntervalSince1970: e.modificationTime)))修改"),
                    icon: .file(path),
                    targets: [CleanTarget(path: path)],
                    safety: .caution, selectedByDefault: false,
                    note: ext == "iso" ? L("光盘映像，可能是虚拟机系统镜像") : (isBundle ? nil : L("安装完成后通常可以删除")),
                    preferTrash: true, groupKey: "installers.file.\(path)"))
            }
        }

        for name in Paths.children("/Applications") where name.hasPrefix("Install macOS") && name.hasSuffix(".app") {
            let p = Paths.join("/Applications", name)
            items.append(JunkItem(
                id: "installers.macos.\(name)", category: .installers,
                title: name.replacingOccurrences(of: ".app", with: ""),
                detail: L("macOS 安装器"), icon: .file(p), targets: [CleanTarget(path: p)],
                safety: .caution, note: L("仅在需要制作启动盘或重装系统时才需要保留"), preferTrash: true))
        }
        return items
    }

    static func mountedDiskImages() -> Set<String> {
        let r = Shell.run("/usr/bin/hdiutil", ["info", "-plist"], timeout: 10)
        guard r.ok, let data = r.stdout.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let images = plist["images"] as? [[String: Any]] else { return [] }
        return Set(images.compactMap { $0["image-path"] as? String })
    }

    private static func collectInstallers(dir: String, depth: Int, reader: BulkDirectoryReader,
                                          into found: inout [(String, BulkEntry)]) {
        guard depth > 0 else { return }
        var subdirs: [String] = []
        reader.forEach(dir) { e in
            let ext = (e.name as NSString).pathExtension.lowercased()
            if installerExtensions.contains(ext) && (e.kind == .file || (e.kind == .directory && ext == "pkg")) {
                var entry = e
                if e.kind == .directory {
                    entry.allocatedSize = SizeCalculator().size(of: Paths.join(dir, e.name)).bytes
                }
                found.append((Paths.join(dir, e.name), entry))
            } else if e.kind == .directory && !e.isHidden && !e.isMountPoint && ext.isEmpty {
                subdirs.append(Paths.join(dir, e.name))
            }
        }
        for s in subdirs { collectInstallers(dir: s, depth: depth - 1, reader: reader, into: &found) }
    }

    // MARK: - Time Machine 本地快照

    static func snapshots(_ ctx: JunkContext) -> [JunkItem] {
        let r = Shell.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"], timeout: 20)
        guard r.ok else { return [] }
        var items: [JunkItem] = []
        for line in r.stdout.split(whereSeparator: \.isNewline) {
            let s = line.trimmingCharacters(in: .whitespaces)
            let prefix = "com.apple.TimeMachine.", suffix = ".local"
            guard s.hasPrefix(prefix), s.hasSuffix(suffix) else { continue }
            let date = String(s.dropFirst(prefix.count).dropLast(suffix.count))
            items.append(JunkItem(
                id: "snapshot.\(date)", category: .snapshots, title: L("本地快照 \(date)"),
                detail: s, icon: .symbol("clock.badge.checkmark"),
                commands: [CommandSpec(executable: "/usr/bin/tmutil",
                                       arguments: ["deletelocalsnapshots", date], needsAdmin: true)],
                safety: .caution,
                note: L("快照大小无法精确统计。它们占用“可清除”空间，删除文件后若有快照，空间要等快照删除后才会真正释放")))
        }
        return items
    }

    // MARK: - 日志

    static func userLogs(_ ctx: JunkContext) -> [JunkItem] {
        var items: [JunkItem] = []
        let crash = ctx.contents(["~/Library/Logs/DiagnosticReports", "~/Library/Application Support/CrashReporter"])
        if !crash.isEmpty {
            items.append(JunkItem(
                id: "logs.crash", category: .logs, title: L("崩溃报告"), detail: L("应用崩溃时生成的诊断报告"),
                icon: .symbol("exclamationmark.triangle"), targets: crash, safety: .safe))
        }
        let simLogs = ctx.contents(["~/Library/Logs/CoreSimulator"])
        if !simLogs.isEmpty {
            items.append(JunkItem(
                id: "logs.coresimulator", category: .developer, title: L("模拟器日志"),
                icon: .app("com.apple.iphonesimulator"), targets: simLogs, safety: .safe))
        }
        var targets: [CleanTarget] = []
        let root = ctx.lib("Logs")
        for name in Paths.children(root) where name != "DiagnosticReports" && name != "CoreSimulator" {
            let p = Paths.join(root, name)
            if Paths.isSymlink(p) { continue }
            targets.append(Paths.isDirectory(p) ? CleanTarget(path: p, mode: .contents) : CleanTarget(path: p))
        }
        if !targets.isEmpty {
            items.append(JunkItem(
                id: "logs.apps", category: .logs, title: L("应用日志"), detail: L("~/Library/Logs 以及应用数据目录中的日志"),
                icon: .symbol("doc.text"), targets: targets, safety: .safe, groupKey: "logs.apps"))
        }
        return items
    }

    static func systemLogs(_ ctx: JunkContext) -> [JunkItem] {
        var targets: [CleanTarget] = []
        if Paths.isDirectory("/Library/Logs") {
            targets.append(CleanTarget(path: "/Library/Logs", mode: .contents, needsAdmin: true))
        }
        if Paths.isDirectory("/private/var/log") {
            targets.append(CleanTarget(path: "/private/var/log", mode: .contents, olderThanDays: 7, needsAdmin: true))
        }
        guard !targets.isEmpty else { return [] }
        return [JunkItem(
            id: "logs.system", category: .logs, title: L("系统日志"), detail: L("/Library/Logs、/var/log（7 天前）"),
            icon: .symbol("gearshape.2"), targets: targets, safety: .caution,
            note: L("需要输入管理员密码；部分系统日志排查问题时有用"))]
    }

    // MARK: - 临时文件

    static func temporary(_ ctx: JunkContext) -> [JunkItem] {
        var items: [JunkItem] = []
        if Paths.isDirectory(ctx.tempDir) {
            items.append(JunkItem(
                id: "temp.tmpdir", category: .temporary, title: L("系统临时文件"),
                detail: L("超过 3 天未修改 · \(Paths.display(ctx.tempDir))"), icon: .symbol("clock.arrow.circlepath"),
                targets: [CleanTarget(path: ctx.tempDir, mode: .contents, olderThanDays: 3)], safety: .safe))
        }
        let cutoff = Date().addingTimeInterval(-86400)
        let partial = ctx.existing([
            "~/Downloads/*.download", "~/Downloads/*.crdownload", "~/Downloads/*.part",
            "~/Downloads/*.partial", "~/Downloads/*.opdownload",
        ]).filter { (Paths.modificationDate($0) ?? Date()) < cutoff }
        if !partial.isEmpty {
            items.append(JunkItem(
                id: "temp.partialdownloads", category: .temporary, title: L("未完成的下载"),
                detail: L("浏览器中断后遗留的 .download / .crdownload 文件"), icon: .symbol("arrow.down.circle.dotted"),
                targets: partial.map { CleanTarget(path: $0) }, safety: .safe))
        }
        return items
    }
}

/// 有深度限制的目录查找。
enum DirFinder {
    static func findDirectories(named names: Set<String>, under root: String, maxDepth: Int,
                                skipping: Set<String> = [], into out: inout [String]) {
        let reader = BulkDirectoryReader()
        var stack: [(String, Int)] = [(root, 0)]
        while let (dir, depth) = stack.popLast() {
            reader.forEach(dir) { e in
                guard e.kind == .directory, !e.isMountPoint else { return }
                let p = Paths.join(dir, e.name)
                if names.contains(e.name) { out.append(p); return }
                if skipping.contains(e.name) { return }
                if depth + 1 < maxDepth { stack.append((p, depth + 1)) }
            }
        }
    }
}
