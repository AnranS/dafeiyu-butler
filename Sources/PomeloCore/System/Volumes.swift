import Darwin
import DiskArbitration
import Foundation

/// 一个已挂载的卷：启动盘、外置硬盘 / U 盘 / SD 卡、网络共享、磁盘映像
public struct VolumeInfo: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Codable {
        /// 启动盘
        case startup
        /// 内置的其他分区、第二块内置盘
        case internalDisk
        /// 外置硬盘、U 盘、SD 卡
        case external
        /// SMB / NFS / AFP 等网络共享
        case network
        /// 挂载的磁盘映像（.dmg）
        case diskImage
    }

    public var name: String
    public var mountPath: String
    public var total: Int64
    /// 可用空间（普通用户能用的部分）
    public var free: Int64
    public var kind: Kind
    /// statfs 报的文件系统类型：apfs、hfs、exfat、msdos、ntfs、smbfs……
    public var fileSystem: String
    /// 连接方式：USB、Thunderbolt、Secure Digital……查不到时是 nil
    public var connection: String?
    public var isReadOnly: Bool
    public var isEjectable: Bool
    /// SD 卡（图标不一样）
    public var isSDCard = false

    public init(name: String, mountPath: String, total: Int64, free: Int64, kind: Kind, fileSystem: String,
                connection: String? = nil, isReadOnly: Bool = false, isEjectable: Bool = false) {
        self.name = name
        self.mountPath = mountPath
        self.total = total
        self.free = free
        self.kind = kind
        self.fileSystem = fileSystem
        self.connection = connection
        self.isReadOnly = isReadOnly
        self.isEjectable = isEjectable
    }

    public var id: String { mountPath }
    public var used: Int64 { max(0, total - free) }
    public var usedFraction: Double { total > 0 ? min(1, Double(used) / Double(total)) : 0 }
    public var freeFraction: Double { total > 0 ? min(1, Double(free) / Double(total)) : 0 }
    /// 剩余百分比（0–100）
    public var freePercent: Int { Int((freeFraction * 100).rounded()) }
    /// 空间不足：剩余不到 10%（小盘按 10% 算，大盘最多按 20 GB 算）
    public var isLow: Bool { total > 0 && free < min(20_000_000_000, total / 10) }

    /// 文件系统的显示名
    public var fileSystemName: String { Volumes.fileSystemName(fileSystem) }

    /// “外置 · ExFAT · USB” 这样的一行说明
    public var summary: String {
        var parts = [Volumes.kindName(kind), fileSystemName]
        if let connection, kind == .external { parts.append(connection) }
        if isReadOnly, kind != .startup { parts.append(L("只读")) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

public enum Volumes {
    /// 已挂载、在访达里看得见的卷：启动盘在最前，然后是内置、外置、网络卷。
    ///
    /// 不会卡住：列表来自 `getfsstat(MNT_NOWAIT)`（内核里缓存的数字，不去问设备）。
    /// 本地卷再用 `statfs` 取一次最新的可用空间；网络卷只用缓存的数字——
    /// 服务器连不上时对它调 statfs 会一直等到超时。
    /// - Parameters:
    ///   - includeDiskImages: 是否包含挂载的磁盘映像（装软件时挂的 .dmg，默认不要）
    ///   - includeHidden: 是否包含不在访达里显示的卷（测试用）
    public static func mounted(includeDiskImages: Bool = false, includeHidden: Bool = false) -> [VolumeInfo] {
        let session = DASessionCreate(kCFAllocatorDefault)
        var out: [VolumeInfo] = []
        for var fs in mountTable() {
            let path = string(&fs.f_mntonname)
            let flags = Int32(bitPattern: fs.f_flags)
            let isRoot = path == "/"
            guard isRoot || path.hasPrefix("/Volumes/") else { continue }
            if !isRoot, flags & MNT_DONTBROWSE != 0, !includeHidden { continue }
            let isLocal = flags & MNT_LOCAL != 0
            let type = string(&fs.f_fstypename)

            if isRoot {
                // 启动盘的数字和名字跟 App 其他地方保持一致
                let d = DiskInfo.current(includePurgeable: false)
                out.append(VolumeInfo(name: d.volumeName, mountPath: "/", total: d.total, free: d.free, kind: .startup,
                                      fileSystem: type, isReadOnly: false, isEjectable: false))
                continue
            }
            if isLocal {
                var fresh = MountEntry()
                if statfs(path, &fresh) == 0 { fs = fresh }
            }
            let total = Int64(clamping: fs.f_blocks) * Int64(fs.f_bsize)
            guard total > 0 else { continue }
            let free = Int64(clamping: fs.f_bavail) * Int64(fs.f_bsize)

            var name = (path as NSString).lastPathComponent
            var facts = DeviceFacts()
            if isLocal, let session {
                facts = deviceFacts(mountPath: path, session: session)
                if let n = facts.volumeName, !n.isEmpty { name = n }
            }
            let kind = classify(isRoot: false, isLocal: isLocal, facts: facts)
            if kind == .diskImage, !includeDiskImages { continue }
            var info = VolumeInfo(name: name, mountPath: path, total: total, free: free, kind: kind, fileSystem: type,
                                  connection: connectionName(facts.deviceProtocol),
                                  isReadOnly: flags & MNT_RDONLY != 0,
                                  isEjectable: kind != .internalDisk)
            info.isSDCard = facts.deviceProtocol == "Secure Digital"
            out.append(info)
        }
        return out.sorted { a, b in
            let (ra, rb) = (rank(a.kind), rank(b.kind))
            return ra != rb ? ra < rb : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// 某个路径所在的卷（不在列表里时返回 nil）
    public static func volume(containing path: String, in volumes: [VolumeInfo]) -> VolumeInfo? {
        volumes.filter { $0.mountPath != "/" && Paths.isSameOrDescendant(path, of: $0.mountPath) }
            .max { $0.mountPath.count < $1.mountPath.count }
    }

    // MARK: 分类

    /// DiskArbitration 里跟分类有关的几项
    struct DeviceFacts: Equatable {
        var isInternal: Bool?
        var isRemovable = false
        var isEjectable = false
        var deviceProtocol: String?
        var model: String?
        var volumeName: String?
    }

    static func classify(isRoot: Bool, isLocal: Bool, facts: DeviceFacts) -> VolumeInfo.Kind {
        if isRoot { return .startup }
        if !isLocal { return .network }
        if facts.deviceProtocol == "Virtual Interface" || facts.model?.trimmingCharacters(in: .whitespaces) == "Disk Image" {
            return .diskImage
        }
        // 机身上的 SD 卡槽算“内置”设备，但卡是能拔的，当外置盘看
        if facts.isInternal == true, !facts.isRemovable, !facts.isEjectable { return .internalDisk }
        return .external
    }

    private static func rank(_ k: VolumeInfo.Kind) -> Int {
        switch k {
        case .startup: 0
        case .internalDisk: 1
        case .external: 2
        case .network: 3
        case .diskImage: 4
        }
    }

    public static func kindName(_ kind: VolumeInfo.Kind) -> String {
        switch kind {
        case .startup: L("启动盘")
        case .internalDisk: L("内置")
        case .external: L("外置")
        case .network: L("网络")
        case .diskImage: L("磁盘映像")
        }
    }

    public static func fileSystemName(_ type: String) -> String {
        switch type.lowercased() {
        case "apfs": "APFS"
        case "hfs": "HFS+"
        case "exfat": "ExFAT"
        case "msdos": "FAT"
        case "ntfs": "NTFS"
        case "smbfs": "SMB"
        case "nfs": "NFS"
        case "afpfs": "AFP"
        case "webdav": "WebDAV"
        case "udf": "UDF"
        case "cd9660": "ISO 9660"
        case "": ""
        default: type.uppercased()
        }
    }

    /// DiskArbitration 的协议名里有几个不直观，换成常见的叫法
    static func connectionName(_ proto: String?) -> String? {
        guard let proto, !proto.isEmpty else { return nil }
        switch proto {
        case "Secure Digital": return L("SD 卡")
        case "Apple Fabric", "PCI-Express", "PCI": return nil   // 内部总线，对用户没意义
        case "Virtual Interface": return nil
        default: return proto
        }
    }

    // MARK: 路径在哪个卷上

    /// 现在挂着的卷：挂载点、是不是本地卷。来自挂载表（内核里缓存的），不去问设备
    static func mountPoints() -> [(path: String, isLocal: Bool)] {
        mountTable().map { entry in
            var fs = entry
            return (string(&fs.f_mntonname), Int32(bitPattern: fs.f_flags) & MNT_LOCAL != 0)
        }
    }

    /// path 落在本地卷上吗——只拿路径和挂载点比，不碰 path 本身（它在连不上的网络卷上时，一碰就要等到超时）。
    /// path 要是绝对路径；里面的 . 和 .. 按字面消掉，不解符号链接
    static func isOnLocalVolume(_ path: String, mounts: [(path: String, isLocal: Bool)]) -> Bool {
        var parts: [Substring] = []
        for c in path.split(separator: "/", omittingEmptySubsequences: true) {
            if c == "." { continue }
            if c == ".." { _ = parts.popLast() } else { parts.append(c) }
        }
        let clean = "/" + parts.joined(separator: "/")
        var best: (length: Int, isLocal: Bool) = (-1, true)
        for m in mounts {
            let inside = m.path == "/" || clean == m.path || clean.hasPrefix(m.path + "/")
            if inside, m.path.utf8.count > best.length { best = (m.path.utf8.count, m.isLocal) }
        }
        return best.isLocal
    }

    // MARK: 底层

    /// statfs 既是结构体又是函数，写在类型位置上要有个别名
    private typealias MountEntry = statfs

    private static func mountTable() -> [MountEntry] {
        let n = getfsstat(nil, 0, MNT_NOWAIT)
        guard n > 0 else { return [] }
        var buf = Array(repeating: MountEntry(), count: Int(n) + 8)
        let got = buf.withUnsafeMutableBufferPointer { p in
            getfsstat(p.baseAddress, Int32(MemoryLayout<MountEntry>.stride * p.count), MNT_NOWAIT)
        }
        guard got > 0 else { return [] }
        return Array(buf.prefix(Int(got)))
    }

    /// 结构体里定长的 C 字符数组 → String
    private static func string<T>(_ field: inout T) -> String {
        withUnsafePointer(to: &field) { p in
            p.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { String(cString: $0) }
        }
    }

    private static func deviceFacts(mountPath: String, session: DASession) -> DeviceFacts {
        let url = URL(fileURLWithPath: mountPath, isDirectory: true) as CFURL
        guard let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url),
              let desc = DADiskCopyDescription(disk) as? [String: Any] else { return DeviceFacts() }
        var f = DeviceFacts()
        f.isInternal = desc[kDADiskDescriptionDeviceInternalKey as String] as? Bool
        f.isRemovable = (desc[kDADiskDescriptionMediaRemovableKey as String] as? Bool) ?? false
        f.isEjectable = (desc[kDADiskDescriptionMediaEjectableKey as String] as? Bool) ?? false
        f.deviceProtocol = desc[kDADiskDescriptionDeviceProtocolKey as String] as? String
        f.model = desc[kDADiskDescriptionDeviceModelKey as String] as? String
        f.volumeName = desc[kDADiskDescriptionVolumeNameKey as String] as? String
        return f
    }
}
