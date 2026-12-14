import AppKit
import Observation
import PomeloCore
import SwiftUI

/// 菜单栏上可以显示的指标
enum MenuBarItem: String, CaseIterable, Identifiable {
    case network, cpu, gpu, memory, temperature, disk, diskPercent, aiQuota

    var id: String { rawValue }

    var title: String {
        switch self {
        case .network: return L("网速")
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return L("内存")
        case .temperature: return L("温度")
        case .disk: return L("磁盘可用空间")
        case .diskPercent: return L("磁盘剩余百分比")
        case .aiQuota: return L("AI 余量")
        }
    }
}

/// 菜单栏监控：定时采样，生成菜单栏上的小图，给监控面板提供数据。
@MainActor
@Observable
final class MonitorModel {
    var snapshot: MonitorSnapshot?
    var cpuHistory: [Double] = []
    var memoryHistory: [Double] = []
    var downHistory: [Double] = []
    var upHistory: [Double] = []
    var diskReadHistory: [Double] = []
    var diskWriteHistory: [Double] = []
    var gpuHistory: [Double] = []
    var cpuTempHistory: [Double] = []
    var gpuTempHistory: [Double] = []
    /// 菜单栏上显示的图（模板图，自动适配深浅色菜单栏）
    var menuBarImage: NSImage?

    /// 有详情界面（菜单栏面板 / 监控页）打开时才采样进程列表；平时只采样几项计数器，开销很小
    private(set) var detailViewers = 0
    var showsDetail: Bool { detailViewers > 0 }

    func beginDetail() {
        detailViewers += 1
        if timer == nil { start() } else { tick() }
    }

    func endDetail() {
        detailViewers = max(0, detailViewers - 1)
        // 菜单栏没开、也没有界面在看时，停止采样
        if detailViewers == 0 && !prefs.showMenuBarMonitor { stop() }
    }

    @ObservationIgnored private let prefs: Preferences
    /// 菜单栏“AI 余量”的数据（AppModel 启动时接上）
    @ObservationIgnored var aiRemaining: () -> Double? = { nil }
    @ObservationIgnored private let sampler = SystemSampler()
    @ObservationIgnored private let queue = DispatchQueue(label: "app.pomelo.monitor", qos: .utility)
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var sampling = false
    /// 保留的历史点数（2 秒一个点约 5 分钟）
    static let historyLength = 150

    init(prefs: Preferences) {
        self.prefs = prefs
    }

    func start() {
        timer?.invalidate()
        let t = Timer(timeInterval: max(1, prefs.monitorInterval), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func tick() {
        guard !sampling else { return }
        sampling = true
        let withProcesses = showsDetail
        let sampler = self.sampler
        queue.async {
            let s = sampler.sample(includeProcesses: withProcesses)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.apply(s) }
            }
        }
    }

    private func apply(_ s: MonitorSnapshot) {
        sampling = false
        snapshot = s
        func push(_ arr: inout [Double], _ v: Double) {
            arr.append(v)
            if arr.count > MonitorModel.historyLength { arr.removeFirst(arr.count - MonitorModel.historyLength) }
        }
        push(&cpuHistory, s.cpu.total)
        push(&memoryHistory, s.memory.usedFraction)
        push(&downHistory, s.network.download)
        push(&upHistory, s.network.upload)
        push(&diskReadHistory, s.diskIO.read)
        push(&diskWriteHistory, s.diskIO.write)
        push(&gpuHistory, s.gpu?.utilization ?? 0)
        if let t = s.sensors.cpu { push(&cpuTempHistory, t) }
        if let t = s.sensors.gpu { push(&gpuTempHistory, t) }
        renderMenuBar()
    }

    func renderMenuBar() {
        let items = prefs.menuBarItems.compactMap(MenuBarItem.init(rawValue:))
        guard !items.isEmpty else {
            menuBarImage = nil
            return
        }
        let renderer = ImageRenderer(content: MenuBarLabelContent(snapshot: snapshot, items: items, aiRemaining: aiRemaining()))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        if let img = renderer.nsImage {
            img.isTemplate = true
            menuBarImage = img
        }
    }
}

/// 菜单栏上的内容：两行小字，和 Lemon 的状态栏样式类似。渲染成模板图使用。
struct MenuBarLabelContent: View {
    let snapshot: MonitorSnapshot?
    let items: [MenuBarItem]
    /// AI 订阅剩得最少的那个窗口（%）
    var aiRemaining: Double? = nil

    var body: some View {
        HStack(spacing: 7) {
            ForEach(items) { item in
                switch item {
                case .network:
                    VStack(alignment: .trailing, spacing: -1) {
                        Text("↑ " + SpeedFormat.compact(snapshot?.network.upload ?? 0))
                        Text("↓ " + SpeedFormat.compact(snapshot?.network.download ?? 0))
                    }
                    .frame(width: 54, alignment: .trailing)
                case .cpu:
                    twoLine("CPU", percent(snapshot?.cpu.total))
                case .gpu:
                    twoLine("GPU", percent(snapshot?.gpu?.utilization))
                case .temperature:
                    twoLine(L("温度"), snapshot?.sensors.cpu.map { "\(Int($0.rounded()))°" } ?? "--")
                case .memory:
                    twoLine(L("内存"), percent(snapshot?.memory.usedFraction))
                case .disk:
                    twoLine(L("磁盘"), snapshot.map { compactBytes($0.disk.free) } ?? "--")
                case .diskPercent:
                    twoLine(L("磁盘"), percent(snapshot.flatMap { $0.disk.total > 0 ? Double($0.disk.free) / Double($0.disk.total) : nil }))
                case .aiQuota:
                    twoLine("AI", aiRemaining.map { "\(Int($0.rounded()))%" } ?? "--")
                }
            }
        }
        .font(.system(size: 9, weight: .semibold).monospacedDigit())
        .foregroundStyle(.black)
        .frame(height: 22)
        .fixedSize()
    }

    private func twoLine(_ label: String, _ value: String) -> some View {
        VStack(spacing: -1) {
            Text(label).font(.geist(8, .medium))
            Text(value)
        }
        .frame(minWidth: 28)
    }

    private func percent(_ v: Double?) -> String {
        guard let v else { return "--" }
        return "\(Int((v * 100).rounded()))%"
    }

    private func compactBytes(_ b: Int64) -> String {
        let gb = Double(b) / 1e9
        return gb >= 100 ? String(format: "%.0fG", gb) : String(format: "%.1fG", gb)
    }
}
