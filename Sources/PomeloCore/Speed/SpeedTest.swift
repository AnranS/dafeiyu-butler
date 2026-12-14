import Darwin
import Foundation

// MARK: - 磁盘测速

/// 一次磁盘测速的结果。速度单位 MB/s（1 MB = 1,000,000 字节，和磁盘厂商的标称一致）
public struct DiskSpeedResult: Codable, Equatable, Sendable {
    public var date: Date
    public var volumeName: String
    /// 测试文件大小
    public var sizeBytes: Int64
    public var seqWrite: Double
    public var seqRead: Double
    /// 4K 随机写 / 读（单线程、队列深度 1）
    public var randomWrite: Double
    public var randomRead: Double

    public init(date: Date = Date(), volumeName: String, sizeBytes: Int64, seqWrite: Double, seqRead: Double, randomWrite: Double, randomRead: Double) {
        self.date = date
        self.volumeName = volumeName
        self.sizeBytes = sizeBytes
        self.seqWrite = seqWrite
        self.seqRead = seqRead
        self.randomWrite = randomWrite
        self.randomRead = randomRead
    }

    /// 4K 随机读写每秒的次数
    public static func iops(_ mbps: Double) -> Double { mbps * 1_000_000 / Double(DiskSpeedTest.randomBlock) }
}

/// 能测的磁盘：启动盘 + /Volumes 下可写的外接盘、网络盘
public struct SpeedTestVolume: Identifiable, Equatable, Sendable {
    /// 挂载点
    public var id: String { mountPath }
    public var name: String
    public var mountPath: String
    /// 测试文件放在这里
    public var directory: String
    public var free: Int64
    public var total: Int64
    public var isStartup: Bool
    public var isInternal: Bool
    public var isNetwork: Bool

    public init(name: String, mountPath: String, directory: String, free: Int64, total: Int64, isStartup: Bool, isInternal: Bool, isNetwork: Bool) {
        self.name = name
        self.mountPath = mountPath
        self.directory = directory
        self.free = free
        self.total = total
        self.isStartup = isStartup
        self.isInternal = isInternal
        self.isNetwork = isNetwork
    }
}

public enum DiskSpeedError: Error, Equatable, Sendable {
    case notEnoughSpace(need: Int64, free: Int64)
    case cannotCreate(Int32)
    case diskFull
    case io(Int32)
    case cancelled

    public var message: String {
        switch self {
        case .notEnoughSpace(let need, let free):
            return L("空间不够：测试需要 \(ByteFormat.string(need))，这块磁盘只剩 \(ByteFormat.string(free))。换小一点的测试大小。")
        case .cannotCreate(let e):
            return L("没法在这块磁盘上创建测试文件（\(String(cString: strerror(e)))）。可能是只读磁盘，或者大肥鱼管家没有访问它的权限。")
        case .diskFull:
            return L("磁盘满了，测试已停止")
        case .io(let e):
            return L("读写出错：\(String(cString: strerror(e)))")
        case .cancelled:
            return L("已停止")
        }
    }
}

/// 磁盘测速：在所选磁盘上写一个临时文件，测顺序写入、顺序读取、4K 随机写入、4K 随机读取，测完立刻删除。
/// 读写都绕过系统缓存（F_NOCACHE），写入的计时包含把数据真正落盘（F_FULLFSYNC），所以测的是磁盘本身的速度。
public enum DiskSpeedTest {
    public enum Phase: String, CaseIterable, Sendable {
        case seqWrite, seqRead, randomWrite, randomRead

        public var title: String {
            switch self {
            case .seqWrite: return L("顺序写入")
            case .seqRead: return L("顺序读取")
            case .randomWrite: return L("4K 随机写入")
            case .randomRead: return L("4K 随机读取")
            }
        }

        /// 进度条里这一步的起止
        var span: (Double, Double) {
            switch self {
            case .seqWrite: return (0, 0.35)
            case .seqRead: return (0.35, 0.6)
            case .randomWrite: return (0.6, 0.8)
            case .randomRead: return (0.8, 1)
            }
        }
    }

    public struct Progress: Sendable {
        public var phase: Phase
        /// 整体进度 0…1
        public var fraction: Double
        /// 这一步到目前的速度（MB/s）；phaseDone 时是这一步的最终结果
        public var mbps: Double
        public var phaseDone: Bool

        public init(phase: Phase, fraction: Double, mbps: Double, phaseDone: Bool) {
            self.phase = phase
            self.fraction = fraction
            self.mbps = mbps
            self.phaseDone = phaseDone
        }
    }

    public static let sizes: [Int64] = [256 << 20, 1 << 30, 4 << 30]
    public static let defaultSize: Int64 = 1 << 30
    static let seqBlock = 8 << 20
    static let randomBlock = 4096
    static let filePrefix = ".dafeiyu-speedtest-"

    /// 测试至少要留下的空间：测试文件 + 2 GB（或 5%）余量
    public static func requiredSpace(size: Int64, total: Int64) -> Int64 {
        size + max(2 << 30, total / 20)
    }

    // MARK: 磁盘列表

    public static func volumes() -> [SpeedTestVolume] {
        var out: [SpeedTestVolume] = []
        let startup = DiskInfo.current()
        out.append(SpeedTestVolume(name: startup.volumeName, mountPath: "/", directory: FileManager.default.temporaryDirectory.path,
                                   free: startup.free, total: startup.total, isStartup: true, isInternal: true, isNetwork: false))
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsReadOnlyKey, .volumeIsInternalKey, .volumeIsLocalKey,
                                      .volumeAvailableCapacityKey, .volumeTotalCapacityKey, .volumeIsBrowsableKey]
        for url in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [] {
            let path = url.standardizedFileURL.path
            guard path.hasPrefix("/Volumes/"), let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            guard v.volumeIsReadOnly != true, v.volumeIsBrowsable != false else { continue }
            out.append(SpeedTestVolume(name: v.volumeName ?? url.lastPathComponent, mountPath: path, directory: path,
                                       free: Int64(v.volumeAvailableCapacity ?? 0), total: Int64(v.volumeTotalCapacity ?? 0),
                                       isStartup: false, isInternal: v.volumeIsInternal ?? false, isNetwork: v.volumeIsLocal == false))
        }
        return out
    }

    /// 测指定的文件夹（所在磁盘的速度）；不是文件夹返回 nil
    public static func volume(at path: String) -> SpeedTestVolume? {
        let url = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeAvailableCapacityKey, .volumeTotalCapacityKey, .isDirectoryKey,
                                         .volumeIsInternalKey, .volumeIsLocalKey, .volumeURLKey]
        guard let v = try? url.resourceValues(forKeys: keys), v.isDirectory == true else { return nil }
        return SpeedTestVolume(name: v.volumeName ?? url.lastPathComponent, mountPath: v.volume?.path ?? path, directory: path,
                               free: Int64(v.volumeAvailableCapacity ?? 0), total: Int64(v.volumeTotalCapacity ?? 0),
                               isStartup: v.volume?.path == "/", isInternal: v.volumeIsInternal ?? false, isNetwork: v.volumeIsLocal == false)
    }

    // MARK: 测试

    /// 同步执行（放在后台线程里调用）。progress 大约每 0.1 秒回调一次
    public static func run(directory: String, volumeName: String, size: Int64, available: Int64, total: Int64,
                           randomSeconds: Double = 3, minimumSeconds: Double = 1.5,
                           progress: (Progress) -> Void = { _ in }, isCancelled: () -> Bool = { false }) throws -> DiskSpeedResult {
        let need = requiredSpace(size: size, total: total)
        guard available >= need else { throw DiskSpeedError.notEnoughSpace(need: need, free: available) }
        removeLeftovers(in: directory)

        let path = (directory as NSString).appendingPathComponent(filePrefix + UUID().uuidString + ".tmp")
        let fd = open(path, O_CREAT | O_EXCL | O_RDWR, 0o600)
        guard fd >= 0 else { throw DiskSpeedError.cannotCreate(errno) }
        defer {
            close(fd)
            unlink(path)
        }
        _ = fcntl(fd, F_NOCACHE, 1)

        var raw: UnsafeMutableRawPointer?
        guard posix_memalign(&raw, 16384, seqBlock) == 0, let buffer = raw else { throw DiskSpeedError.io(ENOMEM) }
        defer { free(buffer) }
        // 随机内容，避免被压缩或去重
        arc4random_buf(buffer, seqBlock)

        var lastReport = Date.distantPast
        func report(_ phase: Phase, _ done: Double, _ mbps: Double) {
            let now = Date()
            guard now.timeIntervalSince(lastReport) >= 0.1 || done >= 1 else { return }
            lastReport = now
            let (a, b) = phase.span
            progress(Progress(phase: phase, fraction: a + (b - a) * min(1, done), mbps: mbps, phaseDone: done >= 1))
        }

        // 顺序读写：每遍完整写 / 读一次文件；一遍不到 minimumSeconds 就多来几遍（最多 5 遍、最长约 6 秒），取最快的一遍
        func sequential(_ phase: Phase) throws -> Double {
            var best = 0.0
            let started = Date()
            var pass = 0
            var firstPass: Double?
            repeat {
                pass += 1
                let t0 = Date()
                var offset: Int64 = 0
                while offset < size {
                    if isCancelled() { throw DiskSpeedError.cancelled }
                    let n = Int(min(Int64(seqBlock), size - offset))
                    if phase == .seqWrite {
                        // 每块开头写上序号，块和块的内容都不一样
                        buffer.storeBytes(of: offset, as: Int64.self)
                        try fullWrite(fd, buffer, n, at: offset)
                    } else {
                        try fullRead(fd, buffer, n, at: offset)
                    }
                    offset += Int64(n)
                    let elapsed = max(Date().timeIntervalSince(t0), 1e-6)
                    // 预计这一步要多久：第一遍的用时（没跑完就按目前的速度估），不到 minimumSeconds 时会多跑几遍
                    let t1 = firstPass ?? elapsed / (Double(offset) / Double(size))
                    let expected = min(max(t1, minimumSeconds), 5 * t1)
                    report(phase, min(0.99, Date().timeIntervalSince(started) / expected), Double(offset) / elapsed / 1_000_000)
                }
                if phase == .seqWrite, fcntl(fd, F_FULLFSYNC) != 0 { _ = fsync(fd) }
                let elapsed = max(Date().timeIntervalSince(t0), 1e-6)
                if firstPass == nil { firstPass = elapsed }
                best = max(best, Double(size) / elapsed / 1_000_000)
            } while Date().timeIntervalSince(started) < minimumSeconds && pass < 5
            report(phase, 1, best)
            return best
        }

        // 4K 随机读写：在测试文件范围内随机挑 4K 对齐的位置，跑 randomSeconds 秒
        func random(_ phase: Phase) throws -> Double {
            let blocks = max(1, size / Int64(randomBlock))
            let t0 = Date()
            var ops = 0
            var elapsed = 0.0
            while elapsed < randomSeconds {
                if isCancelled() { throw DiskSpeedError.cancelled }
                // 每 64 次看一下时间，计时本身的开销可以忽略
                for _ in 0..<64 {
                    let at = Int64.random(in: 0..<blocks) * Int64(randomBlock)
                    if phase == .randomWrite {
                        try fullWrite(fd, buffer, randomBlock, at: at)
                    } else {
                        try fullRead(fd, buffer, randomBlock, at: at)
                    }
                }
                ops += 64
                elapsed = Date().timeIntervalSince(t0)
                report(phase, min(0.99, elapsed / randomSeconds), Double(ops * randomBlock) / elapsed / 1_000_000)
            }
            if phase == .randomWrite, fcntl(fd, F_FULLFSYNC) != 0 { _ = fsync(fd) }
            elapsed = max(Date().timeIntervalSince(t0), 1e-6)
            let mbps = Double(ops * randomBlock) / elapsed / 1_000_000
            report(phase, 1, mbps)
            return mbps
        }

        let w = try sequential(.seqWrite)
        let r = try sequential(.seqRead)
        let rw = try random(.randomWrite)
        let rr = try random(.randomRead)
        return DiskSpeedResult(volumeName: volumeName, sizeBytes: size, seqWrite: w, seqRead: r, randomWrite: rw, randomRead: rr)
    }

    /// 上次测试中途退出（崩溃、强制退出）留下的测试文件
    static func removeLeftovers(in directory: String) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return }
        for name in names where name.hasPrefix(filePrefix) && name.hasSuffix(".tmp") {
            unlink((directory as NSString).appendingPathComponent(name))
        }
    }

    private static func fullWrite(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int, at offset: Int64) throws {
        var done = 0
        while done < count {
            let n = pwrite(fd, buffer + done, count - done, off_t(offset) + off_t(done))
            if n < 0 {
                if errno == EINTR { continue }
                throw errno == ENOSPC ? DiskSpeedError.diskFull : DiskSpeedError.io(errno)
            }
            done += n
        }
    }

    private static func fullRead(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int, at offset: Int64) throws {
        var done = 0
        while done < count {
            let n = pread(fd, buffer + done, count - done, off_t(offset) + off_t(done))
            if n < 0 {
                if errno == EINTR { continue }
                throw DiskSpeedError.io(errno)
            }
            if n == 0 { throw DiskSpeedError.io(EIO) }
            done += n
        }
    }
}

// MARK: - 网络测速

/// 一次网络测速的结果（macOS 自带的 networkQuality，连苹果的测速服务器）
public struct NetworkSpeedResult: Codable, Equatable, Sendable {
    public var date: Date
    /// Mbps
    public var download: Double
    public var upload: Double
    /// 响应能力：网络忙的时候每分钟能完成多少次往返（RPM），越高越不卡
    public var responsiveness: Double?
    /// 空闲时的延迟（毫秒）
    public var idleLatency: Double?
    /// en0 等
    public var interface: String?
    /// wifi / wired / cellular
    public var interfaceType: String?

    public init(date: Date = Date(), download: Double, upload: Double, responsiveness: Double?, idleLatency: Double?,
                interface: String?, interfaceType: String?) {
        self.date = date
        self.download = download
        self.upload = upload
        self.responsiveness = responsiveness
        self.idleLatency = idleLatency
        self.interface = interface
        self.interfaceType = interfaceType
    }

    /// 网络忙时的延迟（毫秒）= 60000 / RPM
    public var loadedLatency: Double? { responsiveness.flatMap { $0 > 0 ? 60_000 / $0 : nil } }

    public var interfaceTitle: String? {
        switch interfaceType {
        case "wifi": return "Wi-Fi"
        case "wired": return L("有线")
        case "cellular": return L("蜂窝网络")
        default: return interface
        }
    }
}

public enum NetworkSpeedError: Error, Equatable, Sendable {
    case unavailable
    case failed(String)
    case cancelled

    public var message: String {
        switch self {
        case .unavailable: return L("这台 Mac 没有 networkQuality（macOS 12 起自带）")
        case .failed(let s): return L("测速失败：\(s)")
        case .cancelled: return L("已停止")
        }
    }
}

public enum NetworkSpeedTest {
    public static let tool = "/usr/bin/networkQuality"
    public static var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: tool) }
    /// 上传、下载同时测；系统版本支持时最长 maxSeconds 秒
    public static func arguments(maxSeconds: Int = 20) -> [String] {
        supportsMaxRuntime ? ["-c", "-M", String(maxSeconds)] : ["-c"]
    }

    /// 较早的 macOS 的 networkQuality 没有 -M（最长时间）
    public static let supportsMaxRuntime: Bool = {
        guard isAvailable else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = ["-h"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        guard (try? p.run()) != nil else { return false }
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return text.contains("-M")
    }()

    /// 同步执行（放在后台线程里调用），大约 10～20 秒。started 把进程交出去，方便中途停止
    public static func run(maxSeconds: Int = 20, started: (Process) -> Void = { _ in }) throws -> NetworkSpeedResult {
        guard isAvailable else { throw NetworkSpeedError.unavailable }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments(maxSeconds: maxSeconds)
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { throw NetworkSpeedError.failed(error.localizedDescription) }
        started(p)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationReason == .uncaughtSignal { throw NetworkSpeedError.cancelled }
        return try parse(data)
    }

    /// 响应能力的等级：≥ 1000 RPM（忙时延迟 ≤ 60 毫秒）高，300…1000 中，< 300 低
    public enum Grade: String, Sendable {
        case low, medium, high

        public init(rpm: Double) {
            self = rpm >= 1000 ? .high : rpm >= 300 ? .medium : .low
        }

        public var title: String {
            switch self {
            case .low: return L("低")
            case .medium: return L("中")
            case .high: return L("高")
            }
        }
    }

    /// 解析 `networkQuality -c` 的 JSON
    public static func parse(_ data: Data, date: Date = Date()) throws -> NetworkSpeedResult {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NetworkSpeedError.failed(L("没有拿到结果"))
        }
        if let code = obj["error_code"] {
            let domain = obj["error_domain"] as? String ?? ""
            throw NetworkSpeedError.failed("\(domain) \(code)".trimmingCharacters(in: .whitespaces))
        }
        func number(_ key: String) -> Double? { (obj[key] as? NSNumber)?.doubleValue }
        guard let dl = number("dl_throughput"), let ul = number("ul_throughput") else {
            throw NetworkSpeedError.failed(L("没有拿到结果"))
        }
        // other.interface-type 形如 {"wifi": 181}，取次数最多的
        let types = ((obj["other"] as? [String: Any])?["interface-type"] as? [String: Any])?
            .compactMap { k, v in (v as? NSNumber).map { (k, $0.intValue) } }
            .max { $0.1 < $1.1 }?.0
        return NetworkSpeedResult(date: date, download: dl / 1_000_000, upload: ul / 1_000_000,
                                  responsiveness: number("responsiveness"), idleLatency: number("base_rtt"),
                                  interface: obj["interface_name"] as? String, interfaceType: types)
    }
}

// MARK: - 显示

public enum SpeedText {
    /// 1234.5 MB/s → “1,235 MB/s”；超过 10000 显示 GB/s
    public static func disk(_ mbps: Double) -> String {
        if mbps >= 10_000 { return String(format: "%.1f GB/s", mbps / 1000) }
        if mbps >= 100 { return "\(Int(mbps.rounded()).formatted()) MB/s" }
        return String(format: "%.1f MB/s", mbps)
    }

    /// 网速 Mbps；超过 1000 显示 Gbps
    public static func network(_ mbps: Double) -> String {
        if mbps >= 1000 { return String(format: "%.2f Gbps", mbps / 1000) }
        if mbps >= 100 { return "\(Int(mbps.rounded())) Mbps" }
        return String(format: "%.1f Mbps", mbps)
    }

    public static func size(_ bytes: Int64) -> String {
        bytes >= 1 << 30 ? "\(bytes >> 30) GB" : "\(bytes >> 20) MB"
    }
}
