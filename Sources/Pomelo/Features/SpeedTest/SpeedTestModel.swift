import Foundation
import Observation
import PomeloCore

/// “测速”页：磁盘读写速度、网速。测试都在后台线程跑，可以随时停止；结果留最近 20 次。
@MainActor
@Observable
final class SpeedTestModel {
    @ObservationIgnored unowned let app: AppModel

    // MARK: 磁盘

    private(set) var volumes: [SpeedTestVolume] = []
    var volumeID = "/"
    var size: Int64 = DiskSpeedTest.defaultSize
    private(set) var diskRunning = false
    private(set) var diskProgress: DiskSpeedTest.Progress?
    /// 测试过程中已经测完的几项
    private(set) var diskPartial: [DiskSpeedTest.Phase: Double] = [:]
    private(set) var diskResult: DiskSpeedResult?
    var diskError: String?
    @ObservationIgnored private var diskStop = StopFlag()

    // MARK: 网络

    private(set) var netRunning = false
    private(set) var netStartedAt: Date?
    private(set) var netResult: NetworkSpeedResult?
    /// 正在测哪一步（就近节点测下载、苹果分配的节点测上传……）
    private(set) var netStage: NetworkSpeedTest.Stage?
    var netError: String?
    @ObservationIgnored private var netStop = StopFlag()
    /// networkQuality 最长跑多久（秒）
    static let netSeconds = 20

    // MARK: 历史

    struct History: Codable {
        var disk: [DiskSpeedResult] = []
        var network: [NetworkSpeedResult] = []
    }

    private(set) var history = History()
    @ObservationIgnored private var loaded = false
    /// 调试截图用示例数据（不读本机的磁盘列表和测速记录）
    @ObservationIgnored private var sample = false
    private static var historyPath: String { Brand.support("SpeedTest/history.json") }

    init(app: AppModel) { self.app = app }

    var selectedVolume: SpeedTestVolume? { volumes.first { $0.id == volumeID } ?? volumes.first }

    func appear() {
        reloadVolumes()
        guard !loaded else { return }
        loaded = true
        if let data = FileManager.default.contents(atPath: Self.historyPath),
           let h = try? JSONDecoder().decode(History.self, from: data) {
            history = h
            if diskResult == nil { diskResult = h.disk.first }
            if netResult == nil { netResult = h.network.first }
        }
    }

    func reloadVolumes() {
        guard !diskRunning, !sample else { return }
        volumes = DiskSpeedTest.volumes()
        if !volumes.contains(where: { $0.id == volumeID }) { volumeID = volumes.first?.id ?? "/" }
    }

    /// 这块盘的空间够不够测这么大
    func fits(_ size: Int64, on v: SpeedTestVolume?) -> Bool {
        guard let v else { return false }
        return v.free >= DiskSpeedTest.requiredSpace(size: size, total: v.total)
    }

    // MARK: 磁盘测速

    func startDisk() {
        guard !diskRunning else { return }
        reloadVolumes()
        guard let v = selectedVolume else { return }
        diskRunning = true
        diskError = nil
        diskPartial = [:]
        diskProgress = DiskSpeedTest.Progress(phase: .seqWrite, fraction: 0, mbps: 0, phaseDone: false)
        let stop = StopFlag()
        diskStop = stop
        let size = self.size
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome: Result<DiskSpeedResult, Error>
            do {
                outcome = .success(try DiskSpeedTest.run(
                    directory: v.directory, volumeName: v.name, size: size, available: v.free, total: v.total,
                    progress: { p in
                        // 按顺序回到主线程（Task 不保证先后）
                        DispatchQueue.main.async { MainActor.assumeIsolated { self?.diskProgressed(p) } }
                    },
                    isCancelled: { stop.isSet }))
            } catch {
                outcome = .failure(error)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.diskFinished(outcome) } }
        }
    }

    func stopDisk() { diskStop.set() }

    private func diskProgressed(_ p: DiskSpeedTest.Progress) {
        guard diskRunning else { return }
        diskProgress = p
        if p.phaseDone { diskPartial[p.phase] = p.mbps }
    }

    private func diskFinished(_ outcome: Result<DiskSpeedResult, Error>) {
        diskRunning = false
        diskProgress = nil
        switch outcome {
        case .success(let r):
            diskResult = r
            diskPartial = [:]
            history.disk.insert(r, at: 0)
            history.disk = Array(history.disk.prefix(20))
            save()
        case .failure(let e):
            let error = e as? DiskSpeedError
            if error != .cancelled { diskError = error?.message ?? e.localizedDescription }
            diskPartial = [:]
        }
        reloadVolumes()
    }

    // MARK: 网络测速

    /// 连哪里（设置里记着，默认就近节点）
    var server: NetworkSpeedServer {
        get { NetworkSpeedServer(rawValue: app.prefs.speedTestServer) ?? .nearby }
        set { app.prefs.speedTestServer = newValue.rawValue }
    }

    func startNetwork() {
        guard !netRunning else { return }
        netRunning = true
        netError = nil
        netStartedAt = Date()
        netStage = nil
        let stop = StopFlag()
        netStop = stop
        let seconds = Self.netSeconds
        let server = server
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome: Result<NetworkSpeedResult, Error>
            do {
                outcome = .success(try NetworkSpeedTest.run(server: server, maxSeconds: seconds, started: { stop.attach($0) }, stage: { s in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.netStage = s } }
                }))
            } catch {
                outcome = .failure(error)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.netFinished(outcome) } }
        }
    }

    func stopNetwork() { netStop.set() }

    private func netFinished(_ outcome: Result<NetworkSpeedResult, Error>) {
        netRunning = false
        netStartedAt = nil
        netStage = nil
        switch outcome {
        case .success(let r):
            netResult = r
            history.network.insert(r, at: 0)
            history.network = Array(history.network.prefix(20))
            save()
        case .failure(let e):
            let error = e as? NetworkSpeedError
            if error != .cancelled && !netStop.isSet { netError = error?.message ?? e.localizedDescription }
        }
    }

    /// 启动器、链接：dafeiyu://speedtest?run=disk|net|all
    func run(_ what: String) {
        switch what.lowercased() {
        case "disk": startDisk()
        case "net", "network": startNetwork()
        case "all", "1", "true", "yes":
            startDisk()
            startNetwork()
        default: break
        }
    }

    func clearHistory() {
        history = History()
        save()
    }

    private func save() {
        let path = Self.historyPath
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(history) {
            FileManager.default.createFile(atPath: path, contents: data)
        }
    }
}

#if DEBUG
extension SpeedTestModel {
    /// 文档截图用的示例数据（不含本机信息，也不写测速记录）
    func loadSample() {
        sample = true
        loaded = true
        let now = Date()
        volumes = [
            SpeedTestVolume(name: "Macintosh HD", mountPath: "/", directory: NSTemporaryDirectory(), free: 812 << 30, total: 2000 << 30,
                            isStartup: true, isInternal: true, isNetwork: false),
            SpeedTestVolume(name: "T7 Shield", mountPath: "/Volumes/T7 Shield", directory: "/Volumes/T7 Shield", free: 1210 << 30,
                            total: 2000 << 30, isStartup: false, isInternal: false, isNetwork: false),
        ]
        volumeID = "/"
        let disk = DiskSpeedResult(date: now.addingTimeInterval(-300), volumeName: "Macintosh HD", sizeBytes: 1 << 30,
                                   seqWrite: 6812, seqRead: 10673, randomWrite: 29.5, randomRead: 57.8)
        let net = NetworkSpeedResult(date: now.addingTimeInterval(-120), download: 512.4, upload: 96.8, responsiveness: 1184,
                                     idleLatency: 18, interface: "en0", interfaceType: "wifi",
                                     server: .nearby, appleEndpoint: "jptyo7-edge-fx-049.aaplimg.com")
        diskResult = disk
        netResult = net
        history = History(
            disk: [disk,
                   DiskSpeedResult(date: now.addingTimeInterval(-86_400 * 2), volumeName: "T7 Shield", sizeBytes: 1 << 30,
                                   seqWrite: 948, seqRead: 1012, randomWrite: 14.2, randomRead: 21.6)],
            network: [net,
                      NetworkSpeedResult(date: now.addingTimeInterval(-86_400), download: 286.1, upload: 41.3, responsiveness: 642,
                                         idleLatency: 26, interface: "en0", interfaceType: "wifi"),
                      NetworkSpeedResult(date: now.addingTimeInterval(-86_400 * 3), download: 938.7, upload: 912.5, responsiveness: 2310,
                                         idleLatency: 6, interface: "en7", interfaceType: "wired")])
    }
}
#endif

/// 后台测试的停止开关；网络测速时顺便记住 networkQuality 进程，停止时结束它（只结束我们自己启动的这个进程）
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var process: Process?

    var isSet: Bool { lock.withLock { stopped } }

    func set() {
        let p: Process? = lock.withLock {
            stopped = true
            return process
        }
        if let p, p.isRunning { p.terminate() }
    }

    func attach(_ p: Process) {
        let stopNow: Bool = lock.withLock {
            process = p
            return stopped
        }
        if stopNow, p.isRunning { p.terminate() }
    }
}
