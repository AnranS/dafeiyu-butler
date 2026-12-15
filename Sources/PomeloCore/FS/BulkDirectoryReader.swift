import Darwin
import Foundation

/// 目录项（来自 getattrlistbulk，一次系统调用批量返回名字、类型、占用空间等）。
public struct BulkEntry: Sendable {
    public enum Kind: UInt8, Sendable { case file, directory, symlink, other }

    public var name: String
    public var kind: Kind
    /// 实际占用磁盘空间（所有 fork 的分配大小），对稀疏文件 / 已卸载的 iCloud 文件更准确。
    public var allocatedSize: Int64
    public var logicalSize: Int64
    public var creationTime: Double
    public var modificationTime: Double
    public var accessTime: Double
    public var flags: UInt32
    public var fileID: UInt64
    public var linkCount: UInt32
    public var isMountPoint: Bool

    public static let datalessFlag: UInt32 = 0x4000_0000   // SF_DATALESS
    public static let hiddenFlag: UInt32 = 0x0000_8000     // UF_HIDDEN
    public static let userImmutableFlag: UInt32 = 0x0000_0002 // UF_IMMUTABLE

    /// iCloud 等“仅云端”文件：读取会触发下载，扫描重复文件时必须跳过。
    public var isDataless: Bool { flags & BulkEntry.datalessFlag != 0 }
    public var isHidden: Bool { name.hasPrefix(".") || flags & BulkEntry.hiddenFlag != 0 }
}

/// 每个线程持有一个实例（内部缓冲区不可共享）。
public final class BulkDirectoryReader {
    private let bufferSize: Int
    private let buffer: UnsafeMutableRawPointer
    private var attrList = attrlist()

    public init(bufferSize: Int = 256 * 1024) {
        self.bufferSize = bufferSize
        self.buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
        attrList.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attrList.commonattr = attrgroup_t(truncatingIfNeeded: ATTR_CMN_RETURNED_ATTRS)
            | attrgroup_t(truncatingIfNeeded: ATTR_CMN_NAME)
            | attrgroup_t(truncatingIfNeeded: ATTR_CMN_OBJTYPE)
            | attrgroup_t(truncatingIfNeeded: ATTR_CMN_CRTIME)
            | attrgroup_t(truncatingIfNeeded: ATTR_CMN_MODTIME)
            | attrgroup_t(truncatingIfNeeded: ATTR_CMN_ACCTIME)
            | attrgroup_t(truncatingIfNeeded: ATTR_CMN_FLAGS)
            | attrgroup_t(truncatingIfNeeded: ATTR_CMN_FILEID)
            | attrgroup_t(truncatingIfNeeded: ATTR_CMN_ERROR)
        attrList.dirattr = attrgroup_t(truncatingIfNeeded: ATTR_DIR_MOUNTSTATUS)
        attrList.fileattr = attrgroup_t(truncatingIfNeeded: ATTR_FILE_LINKCOUNT)
            | attrgroup_t(truncatingIfNeeded: ATTR_FILE_TOTALSIZE)
            | attrgroup_t(truncatingIfNeeded: ATTR_FILE_ALLOCSIZE)
    }

    deinit { buffer.deallocate() }

    /// 遍历目录的直接子项。成功返回 0，否则返回 errno（目录本身打不开时）。
    @discardableResult
    public func forEach(_ path: String, _ body: (BulkEntry) -> Void) -> Int32 {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 { return errno }
        defer { close(fd) }

        while true {
            let count = getattrlistbulk(fd, &attrList, buffer, bufferSize, 0)
            if count < 0 {
                let e = errno
                if e == ENOTSUP || e == EINVAL {
                    return fallbackForEach(fd: fd, body)
                }
                return e
            }
            if count == 0 { break }
            var entryPtr = UnsafeRawPointer(buffer)
            for _ in 0..<Int(count) {
                let length = Int(entryPtr.loadUnaligned(as: UInt32.self))
                if length < 24 { break }
                if let entry = BulkDirectoryReader.parse(entryPtr) { body(entry) }
                entryPtr += length
            }
        }
        return 0
    }

    private static let cmnError = attrgroup_t(truncatingIfNeeded: ATTR_CMN_ERROR)
    private static let cmnName = attrgroup_t(truncatingIfNeeded: ATTR_CMN_NAME)
    private static let cmnObjType = attrgroup_t(truncatingIfNeeded: ATTR_CMN_OBJTYPE)
    private static let cmnCrTime = attrgroup_t(truncatingIfNeeded: ATTR_CMN_CRTIME)
    private static let cmnModTime = attrgroup_t(truncatingIfNeeded: ATTR_CMN_MODTIME)
    private static let cmnAccTime = attrgroup_t(truncatingIfNeeded: ATTR_CMN_ACCTIME)
    private static let cmnFlags = attrgroup_t(truncatingIfNeeded: ATTR_CMN_FLAGS)
    private static let cmnFileID = attrgroup_t(truncatingIfNeeded: ATTR_CMN_FILEID)
    private static let dirMount = attrgroup_t(truncatingIfNeeded: ATTR_DIR_MOUNTSTATUS)
    private static let fileLinks = attrgroup_t(truncatingIfNeeded: ATTR_FILE_LINKCOUNT)
    private static let fileTotal = attrgroup_t(truncatingIfNeeded: ATTR_FILE_TOTALSIZE)
    private static let fileAlloc = attrgroup_t(truncatingIfNeeded: ATTR_FILE_ALLOCSIZE)

    /// 按 returned 位图顺序解析一条记录。
    /// 注意：ATTR_CMN_ERROR 只在该条目出错时才会被打包，且紧跟在 returned 位图之后。
    private static func parse(_ entryPtr: UnsafeRawPointer) -> BulkEntry? {
        var cur = entryPtr + 4
        let returned = cur.loadUnaligned(as: attribute_set_t.self)
        cur += 20
        let common = returned.commonattr
        var errCode: UInt32 = 0
        if common & cmnError != 0 {
            errCode = cur.loadUnaligned(as: UInt32.self)
            cur += 4
        }
        var name = ""
        if common & cmnName != 0 {
            let nameOffset = Int(cur.loadUnaligned(as: Int32.self))
            name = String(cString: (cur + nameOffset).assumingMemoryBound(to: CChar.self))
            cur += 8
        }
        if name.isEmpty { return nil }
        if errCode != 0 {
            return BulkEntry(name: name, kind: .other, allocatedSize: 0, logicalSize: 0,
                             creationTime: 0, modificationTime: 0, accessTime: 0, flags: 0,
                             fileID: 0, linkCount: 1, isMountPoint: false)
        }
        var objType: UInt32 = 0
        if common & cmnObjType != 0 { objType = cur.loadUnaligned(as: UInt32.self); cur += 4 }
        var crSec = 0, modSec = 0, accSec = 0
        if common & cmnCrTime != 0 { crSec = cur.loadUnaligned(as: Int.self); cur += 16 }
        if common & cmnModTime != 0 { modSec = cur.loadUnaligned(as: Int.self); cur += 16 }
        if common & cmnAccTime != 0 { accSec = cur.loadUnaligned(as: Int.self); cur += 16 }
        var flags: UInt32 = 0
        if common & cmnFlags != 0 { flags = cur.loadUnaligned(as: UInt32.self); cur += 4 }
        var fileID: UInt64 = 0
        if common & cmnFileID != 0 { fileID = cur.loadUnaligned(as: UInt64.self); cur += 8 }
        var mountStatus: UInt32 = 0
        if returned.dirattr & dirMount != 0 { mountStatus = cur.loadUnaligned(as: UInt32.self); cur += 4 }
        var linkCount: UInt32 = 1
        if returned.fileattr & fileLinks != 0 { linkCount = cur.loadUnaligned(as: UInt32.self); cur += 4 }
        var totalSize: Int64 = 0
        if returned.fileattr & fileTotal != 0 { totalSize = cur.loadUnaligned(as: Int64.self); cur += 8 }
        // 有些文件系统（外置盘上的 FAT / exFAT、部分网络共享）不报“占用空间”，
        // 这时按文件长度算，不然整个盘分析出来都是 0
        var allocSize: Int64 = totalSize
        if returned.fileattr & fileAlloc != 0 { allocSize = cur.loadUnaligned(as: Int64.self); cur += 8 }

        let kind: BulkEntry.Kind
        switch objType {
        case 1: kind = .file        // VREG
        case 2: kind = .directory   // VDIR
        case 5: kind = .symlink     // VLNK
        default: kind = .other
        }
        return BulkEntry(
            name: name,
            kind: kind,
            allocatedSize: kind == .file ? max(0, allocSize) : 0,
            logicalSize: kind == .file ? max(0, totalSize) : 0,
            creationTime: Double(crSec),
            modificationTime: Double(modSec),
            accessTime: Double(accSec),
            flags: flags,
            fileID: fileID,
            linkCount: linkCount,
            isMountPoint: kind == .directory && (mountStatus & 0x3) != 0   // MNTPOINT | TRIGGER
        )
    }

    /// 少数文件系统不支持 getattrlistbulk 时退回 readdir + fstatat。
    private func fallbackForEach(fd: Int32, _ body: (BulkEntry) -> Void) -> Int32 {
        let dupFD = dup(fd)
        guard dupFD >= 0, let dir = fdopendir(dupFD) else { return errno }
        defer { closedir(dir) }
        var parentStat = stat()
        fstat(fd, &parentStat)
        while let ent = readdir(dir) {
            let name = withUnsafePointer(to: &ent.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            var st = stat()
            guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            let fmt = st.st_mode & S_IFMT
            let kind: BulkEntry.Kind = fmt == S_IFREG ? .file : fmt == S_IFDIR ? .directory : fmt == S_IFLNK ? .symlink : .other
            body(BulkEntry(
                name: name,
                kind: kind,
                allocatedSize: kind == .file ? Int64(st.st_blocks) * 512 : 0,
                logicalSize: kind == .file ? Int64(st.st_size) : 0,
                creationTime: Double(st.st_birthtimespec.tv_sec),
                modificationTime: Double(st.st_mtimespec.tv_sec),
                accessTime: Double(st.st_atimespec.tv_sec),
                flags: st.st_flags,
                fileID: UInt64(st.st_ino),
                linkCount: UInt32(st.st_nlink),
                isMountPoint: kind == .directory && st.st_dev != parentStat.st_dev
            ))
        }
        return 0
    }
}

/// 单个文件的 APFS 克隆信息。
public enum CloneInfo {
    /// 返回文件“独占”的字节数（不与其他克隆共享的部分）。不支持时返回 nil。
    public static func privateSize(of path: String) -> Int64? {
        var al = attrlist()
        al.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        al.commonattr = attrgroup_t(truncatingIfNeeded: ATTR_CMN_RETURNED_ATTRS)
        al.forkattr = attrgroup_t(truncatingIfNeeded: ATTR_CMNEXT_PRIVATESIZE)
        let size = 64
        let buf = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { buf.deallocate() }
        let opts = UInt32(FSOPT_NOFOLLOW) | UInt32(FSOPT_ATTR_CMN_EXTENDED)
        guard getattrlist(path, &al, buf, size, opts) == 0 else { return nil }
        // [u_int32 length][attribute_set_t 20][off_t privatesize]
        let returned = (UnsafeRawPointer(buf) + 4).loadUnaligned(as: attribute_set_t.self)
        guard returned.forkattr & attrgroup_t(truncatingIfNeeded: ATTR_CMNEXT_PRIVATESIZE) != 0 else { return nil }
        return (UnsafeRawPointer(buf) + 24).loadUnaligned(as: Int64.self)
    }
}
