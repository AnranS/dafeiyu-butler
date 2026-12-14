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

    /// 上次画的内容：没变就不重画
    @ObservationIgnored private var lastColumns: [MenuBarColumn] = []
    @ObservationIgnored private var lastGlyph: ThemeSkin?

    /// 用 AppKit 在 CPU 上画菜单栏的小字。
    /// 不用 SwiftUI 的 ImageRenderer：在 App 里它走 GPU（RenderBox），每 2 秒画一次会一直占着 270 MB 左右的显存池
    func renderMenuBar() {
        let items = prefs.menuBarItems.compactMap(MenuBarItem.init(rawValue:))
        let columns = items.isEmpty ? [] : MenuBarColumn.make(snapshot: snapshot, items: items, aiRemaining: aiRemaining())
        // 小图标：设置里关掉了、但一项数字都没选时也留着，不然菜单栏上什么都没有、点不到
        let glyph: ThemeSkin? = prefs.menuBarMascot || columns.isEmpty ? prefs.themeSkin : nil
        guard columns != lastColumns || glyph != lastGlyph || menuBarImage == nil else { return }
        lastColumns = columns
        lastGlyph = glyph
        menuBarImage = MenuBarLabelImage.make(columns, glyph: glyph)
    }
}

/// 菜单栏上的一列：上下两行小字
struct MenuBarColumn: Equatable {
    var top: String
    var bottom: String
    /// 网速那一列：两行都是数字、右对齐、固定宽度
    var isNetwork = false

    static func make(snapshot: MonitorSnapshot?, items: [MenuBarItem], aiRemaining: Double?) -> [MenuBarColumn] {
        func percent(_ v: Double?) -> String {
            guard let v else { return "--" }
            return "\(Int((v * 100).rounded()))%"
        }
        func compactBytes(_ b: Int64) -> String {
            let gb = Double(b) / 1e9
            return gb >= 100 ? String(format: "%.0fG", gb) : String(format: "%.1fG", gb)
        }
        return items.map { item in
            switch item {
            case .network:
                return MenuBarColumn(top: "↑ " + SpeedFormat.compact(snapshot?.network.upload ?? 0),
                                     bottom: "↓ " + SpeedFormat.compact(snapshot?.network.download ?? 0), isNetwork: true)
            case .cpu:
                return MenuBarColumn(top: "CPU", bottom: percent(snapshot?.cpu.total))
            case .gpu:
                return MenuBarColumn(top: "GPU", bottom: percent(snapshot?.gpu?.utilization))
            case .temperature:
                return MenuBarColumn(top: L("温度"), bottom: snapshot?.sensors.cpu.map { "\(Int($0.rounded()))°" } ?? "--")
            case .memory:
                return MenuBarColumn(top: L("内存"), bottom: percent(snapshot?.memory.usedFraction))
            case .disk:
                return MenuBarColumn(top: L("磁盘"), bottom: snapshot.map { compactBytes($0.disk.free) } ?? "--")
            case .diskPercent:
                return MenuBarColumn(top: L("磁盘"), bottom: percent(snapshot.flatMap {
                    $0.disk.total > 0 ? Double($0.disk.free) / Double($0.disk.total) : nil
                }))
            case .aiQuota:
                return MenuBarColumn(top: "AI", bottom: aiRemaining.map { "\(Int($0.rounded()))%" } ?? "--")
            }
        }
    }
}

/// 把几列小字画成菜单栏用的模板图（高 22pt，列间距 7pt；网速列宽 54pt、右对齐，其他列至少 28pt、居中）。
/// glyph 不为空时最左边先画形象主题的小图标（SkinGlyph，18pt，和数字隔 4pt）
enum MenuBarLabelImage {
    static let height: CGFloat = 22
    static let spacing: CGFloat = 7
    static let glyphGap: CGFloat = 4

    static func make(_ columns: [MenuBarColumn], glyph: ThemeSkin? = nil) -> NSImage {
        let value = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
        let label = labelFont()
        struct Laid {
            let top: NSAttributedString
            let bottom: NSAttributedString
            let width: CGFloat
            let alignRight: Bool
        }
        let laid = columns.map { c -> Laid in
            let top = NSAttributedString(string: c.top, attributes: [.font: c.isNetwork ? value : label, .foregroundColor: NSColor.black])
            let bottom = NSAttributedString(string: c.bottom, attributes: [.font: value, .foregroundColor: NSColor.black])
            let width = c.isNetwork ? 54 : max(28, ceil(max(top.size().width, bottom.size().width)))
            return Laid(top: top, bottom: bottom, width: width, alignRight: c.isNetwork)
        }
        let lead: CGFloat = glyph == nil ? 0 : SkinGlyph.size + (laid.isEmpty ? 0 : glyphGap)
        let total = lead + laid.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, laid.count - 1))
        let image = NSImage(size: NSSize(width: max(1, total), height: height), flipped: true) { _ in
            // 先画图标（里面会用清除混合挖眼睛，后画的文字不受影响）
            if let glyph, let ctx = NSGraphicsContext.current?.cgContext {
                ctx.saveGState()
                ctx.translateBy(x: 0, y: (height - SkinGlyph.size) / 2)
                SkinGlyph.draw(glyph, in: ctx)
                ctx.restoreGState()
            }
            var x: CGFloat = lead
            for l in laid {
                let s1 = l.top.size(), s2 = l.bottom.size()
                // 两行叠在一起往里收 1pt，整体垂直居中
                var y = ((height - (s1.height + s2.height - 1)) / 2).rounded()
                for (text, size) in [(l.top, s1), (l.bottom, s2)] {
                    let dx = l.alignRight ? l.width - size.width : ((l.width - size.width) / 2).rounded()
                    text.draw(at: NSPoint(x: x + dx, y: y))
                    y += size.height - 1
                }
                x += l.width + spacing
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// 上面一行的小标签：Geist 8pt（没注册上就用系统字体）
    private static func labelFont() -> NSFont {
        if PomeloFonts.available {
            let d = NSFontDescriptor(fontAttributes: [.family: "Geist", .traits: [NSFontDescriptor.TraitKey.weight: NSFont.Weight.medium]])
            if let f = NSFont(descriptor: d, size: 8), f.familyName == "Geist" { return f }
        }
        return NSFont.systemFont(ofSize: 8, weight: .medium)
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
            ForEach(Array(MenuBarColumn.make(snapshot: snapshot, items: items, aiRemaining: aiRemaining).enumerated()), id: \.offset) { _, c in
                if c.isNetwork {
                    VStack(alignment: .trailing, spacing: -1) {
                        Text(verbatim: c.top)
                        Text(verbatim: c.bottom)
                    }
                    .frame(width: 54, alignment: .trailing)
                } else {
                    VStack(spacing: -1) {
                        Text(verbatim: c.top).font(.geist(8, .medium))
                        Text(verbatim: c.bottom)
                    }
                    .frame(minWidth: 28)
                }
            }
        }
        .font(.system(size: 9, weight: .semibold).monospacedDigit())
        .foregroundStyle(.black)
        .frame(height: 22)
        .fixedSize()
    }
}
