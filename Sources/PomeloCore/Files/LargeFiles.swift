import CoreServices
import Foundation
import UniformTypeIdentifiers

public enum FileKind: String, CaseIterable, Sendable, Codable, Identifiable {
    case video, audio, image, archive, diskImage, installer, document, application, other

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .video: return L("视频")
        case .audio: return L("音频")
        case .image: return L("图片")
        case .archive: return L("压缩包")
        case .diskImage: return L("磁盘映像")
        case .installer: return L("安装包")
        case .document: return L("文档")
        case .application: return L("应用 / 包")
        case .other: return L("其他")
        }
    }

    public var symbol: String {
        switch self {
        case .video: return "film"
        case .audio: return "waveform"
        case .image: return "photo"
        case .archive: return "doc.zipper"
        case .diskImage: return "externaldrive"
        case .installer: return "shippingbox"
        case .document: return "doc.text"
        case .application: return "app"
        case .other: return "doc"
        }
    }

    static let diskImageExt: Set<String> = ["dmg", "iso", "img", "sparsebundle", "sparseimage", "vmdk", "qcow2",
                                            "raw", "vdi", "vhd", "vhdx", "pvm", "utm", "vmwarevm", "simruntime", "asif"]
    static let installerExt: Set<String> = ["pkg", "mpkg", "xip", "ipsw", "apk", "aab", "ipa", "msi", "exe", "deb", "rpm"]
    static let archiveExt: Set<String> = ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst", "lz4", "lzma", "cab", "jar", "war"]
    static let cacheLock = NSLock()
    nonisolated(unsafe) static var cache: [String: FileKind] = [:]

    public static func classify(name: String, isPackage: Bool) -> FileKind {
        let ext = (name as NSString).pathExtension.lowercased()
        if ext == "app" { return .application }
        if diskImageExt.contains(ext) { return .diskImage }
        if installerExt.contains(ext) { return .installer }
        if archiveExt.contains(ext) { return .archive }
        if isPackage { return .application }
        if ext.isEmpty { return .other }
        cacheLock.lock()
        if let k = cache[ext] { cacheLock.unlock(); return k }
        cacheLock.unlock()
        var kind = FileKind.other
        if let t = UTType(filenameExtension: ext) {
            if t.conforms(to: .movie) || t.conforms(to: .video) { kind = .video }
            else if t.conforms(to: .audio) { kind = .audio }
            else if t.conforms(to: .image) { kind = .image }
            else if t.conforms(to: .archive) { kind = .archive }
            else if t.conforms(to: .diskImage) { kind = .diskImage }
            else if t.conforms(to: .text) || t.conforms(to: .pdf) || t.conforms(to: .presentation)
                        || t.conforms(to: .spreadsheet) || t.conforms(to: .compositeContent) { kind = .document }
        }
        cacheLock.lock(); cache[ext] = kind; cacheLock.unlock()
        return kind
    }
}

public struct LargeFile: Identifiable, Hashable, Sendable {
    public enum Location: String, Sendable {
        /// 普通用户文件（桌面、文稿、下载等）
        case user
        /// 应用数据（~/Library、隐藏目录）——删除可能影响应用
        case appData
        /// 外接磁盘
        case external
    }

    public var id: String { path }
    public let path: String
    public let name: String
    public let size: Int64
    public let modificationDate: Date
    public var lastOpenedDate: Date?
    public let isPackage: Bool
    public let kind: FileKind
    public let location: Location
    /// 扫描到它那一刻的指纹：删除前拿它核对文件有没有变过（见 StaleCheck）
    public let stamp: FileStamp

    public var effectiveLastUse: Date { max(lastOpenedDate ?? .distantPast, modificationDate) }

    /// 按磁盘上现在的样子重新填一遍（大小、修改时间、指纹）。删除前发现文件变了时用它更新列表里的这一行；
    /// 文件不在了，或者文件和文件夹互相换了，返回 nil。包（文件夹）的大小要整个重算，这里沿用旧值
    public func refreshed() -> LargeFile? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        let now = FileStamp(st)
        guard now.isDirectory == isPackage else { return nil }
        return LargeFile(path: path, name: name, size: isPackage ? size : Int64(st.st_blocks) * 512,
                         modificationDate: Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec)),
                         lastOpenedDate: lastOpenedDate, isPackage: isPackage, kind: kind, location: location, stamp: now)
    }

    /// 照片 / 音乐 / TV 图库：必须在对应 App 中管理，不允许在这里删除
    public var isMediaLibrary: Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return ["photoslibrary", "photolibrary", "migratedphotolibrary", "aplibrary", "musiclibrary", "tvlibrary", "imovielibrary"].contains(ext)
    }
}

#if !APP_STORE
public enum LargeFileFinder {
    public static func find(roots: [String], minSize: Int64, includeLibrary: Bool = true, cancel: CancelToken,
                            progress: (@Sendable (_ files: Int64, _ path: String) -> Void)? = nil) -> [LargeFile] {
        let found = Locked([LargeFile]())
        var options = WalkOptions.userFiles(includeLibrary: includeLibrary)
        options.excludedNames.remove("node_modules")
        let home = Paths.home
        @Sendable func location(_ p: String) -> LargeFile.Location {
            if p.hasPrefix("/Volumes/") { return .external }
            if Paths.isDescendant(p, of: Paths.join(home, "Library")) { return .appData }
            if Paths.isDescendant(p, of: home) {
                let rel = p.dropFirst(home.count + 1)
                if rel.hasPrefix(".") || rel.contains("/.") { return .appData }
                return .user
            }
            return .appData
        }
        FileWalker.walk(roots: roots, options: options, cancel: cancel,
                        progress: { _, files, path in progress?(files, path) },
                        onFiles: { dir, files in
                            var local: [LargeFile] = []
                            for e in files where e.allocatedSize >= minSize {
                                let p = Paths.join(dir, e.name)
                                // 取不到指纹 = 刚列出来就不见了，不用列
                                guard let stamp = FileStamp.current(p), !stamp.isDirectory else { continue }
                                local.append(LargeFile(
                                    path: p, name: e.name, size: e.allocatedSize,
                                    modificationDate: Date(timeIntervalSince1970: e.modificationTime),
                                    lastOpenedDate: nil, isPackage: false,
                                    kind: FileKind.classify(name: e.name, isPackage: false), location: location(p), stamp: stamp))
                            }
                            if !local.isEmpty { found.withLock { $0.append(contentsOf: local) } }
                        },
                        onPackage: { path, e in
                            let size = SizeCalculator().size(of: path, cancel: cancel).bytes
                            guard size >= minSize, let stamp = FileStamp.current(path), stamp.isDirectory else { return }
                            let f = LargeFile(path: path, name: e.name, size: size,
                                              modificationDate: Date(timeIntervalSince1970: e.modificationTime),
                                              lastOpenedDate: nil, isPackage: true,
                                              kind: FileKind.classify(name: e.name, isPackage: true), location: location(path),
                                              stamp: stamp)
                            found.withLock { $0.append(f) }
                        })
        var results = found.withLock { $0 }
        results.sort { $0.size > $1.size }
        // “上次打开时间”来自 Spotlight 元数据
        let capped = min(results.count, 3000)
        let dates = Locked([Date?](repeating: nil, count: capped))
        let snapshot = results
        DispatchQueue.concurrentPerform(iterations: capped) { i in
            let d = Spotlight.lastUsedDate(snapshot[i].path)
            dates.withLock { $0[i] = d }
        }
        let ds = dates.withLock { $0 }
        for i in 0..<capped { results[i].lastOpenedDate = ds[i] }
        return results
    }
}

public enum Spotlight {
    public static func lastUsedDate(_ path: String) -> Date? {
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }
}
#endif
