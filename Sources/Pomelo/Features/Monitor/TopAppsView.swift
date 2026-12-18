import AppKit
import PomeloCore
import SwiftUI

// “CPU 占用排行”：哪些应用占了最多 CPU（同一个应用的 Helper 算在它头上）。
// 一条分段的胶囊条（每段一个应用，鼠标停上去看是谁、占多少），下面前三名的图例；展开看前五名，普通应用可以直接退出（先确认）。
// 也能切到按内存排。只在面板 / 监控页开着时采样进程（和进程列表一样）。

enum AppRankMetric: Hashable {
    case cpu, memory
}

struct TopAppsSection: View {
    let snapshot: MonitorSnapshot
    /// 大一号（监控页）：一开始就展开
    var large = false
    @Environment(AppModel.self) private var model
    @State private var metric = AppRankMetric.cpu
    @State private var expanded = false
    @State private var hovered: String?

    private var share: AppShare { metric == .cpu ? snapshot.appsByCPU : snapshot.appsByMemory }
    private var cores: Int { snapshot.cpuInfo.logicalCores }

    var body: some View {
        let share = self.share
        let open = expanded || large
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(metric == .cpu ? L("CPU 占用排行") : L("内存占用排行")).font(.uiCallout.weight(.semibold))
                MetricPills(metric: $metric)
                Spacer(minLength: 4)
                if share.count > 0 {
                    Text(summary(share)).font(.uiCaption).foregroundStyle(Theme.ink3).monospacedDigit().lineLimit(1)
                }
                if !large {
                    Button {
                        withAnimation(Motion.ease) { expanded.toggle() }
                    } label: {
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                            .foregroundStyle(Theme.ink3)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(expanded ? L("收起") : L("展开前 5 名"))
                    .accessibilityLabel(Text(expanded ? L("收起") : L("展开前 5 名")))
                }
            }
            if share.apps.isEmpty {
                Text("正在统计…").font(.uiCaption).foregroundStyle(Theme.ink3)
            } else {
                ShareBar(segments: segments(share), hovered: $hovered)
                    .frame(height: large ? 12 : 10)
                if let id = hovered, let app = share.apps.first(where: { $0.id == id }) {
                    // 鼠标停在某一段上：说清是谁、占多少、几个进程
                    HStack(spacing: 6) {
                        AppIconView(app: app, size: 14)
                        Text(verbatim: app.name).lineLimit(1)
                        Text(L("\(app.pids.count) 个进程")).foregroundStyle(Theme.ink3)
                        Spacer(minLength: 4)
                        Text(value(app)).monospacedDigit().foregroundStyle(Theme.ink2)
                    }
                    .font(.uiCaption)
                } else if !open {
                    legend(share)
                }
                if open {
                    VStack(spacing: 2) {
                        ForEach(Array(share.apps.prefix(5).enumerated()), id: \.element.id) { i, app in
                            TopAppRow(app: app, color: Self.color(i), value: value(app), fraction: fraction(app, share))
                        }
                    }
                }
            }
        }
    }

    /// “12 个应用 · 34%”（内存是合计的大小）
    private func summary(_ share: AppShare) -> String {
        let total = metric == .cpu ? "\(Int((share.total * 100).rounded()))%" : ByteFormat.string(Int64(share.total))
        return L("\(share.count) 个应用 · \(total)")
    }

    /// 这个应用占的：CPU 是占整机的百分比（和上面 CPU 的百分比一个口径），内存是大小
    private func value(_ app: AppUsage) -> String {
        if metric == .memory { return ByteFormat.string(app.memory) }
        let f = AppShare.machineFraction(app, logicalCores: cores) * 100
        return f < 10 ? String(format: "%.1f%%", f) : "\(Int(f.rounded()))%"
    }

    private func fraction(_ app: AppUsage, _ share: AppShare) -> Double {
        metric == .memory ? Double(app.memory) / max(1, share.total) : AppShare.machineFraction(app, logicalCores: cores) / max(0.0001, share.total)
    }

    private func legend(_ share: AppShare) -> some View {
        HStack(spacing: 12) {
            ForEach(Array(share.apps.prefix(3).enumerated()), id: \.element.id) { i, app in
                HStack(spacing: 5) {
                    Circle().fill(Self.color(i)).frame(width: 7, height: 7)
                    Text(verbatim: app.name).lineLimit(1).truncationMode(.middle)
                    Text(value(app)).monospacedDigit().foregroundStyle(Theme.ink3)
                }
                .layoutPriority(i == 0 ? 1 : 0)
            }
            Spacer(minLength: 0)
        }
        .font(.uiCaption)
    }

    /// 每个应用一段（宽度按占的比例），前五名以外合成“其他”
    private func segments(_ share: AppShare) -> [ShareBar.Segment] {
        let top = share.apps.prefix(5)
        var out = top.enumerated().map { i, app in
            ShareBar.Segment(id: app.id, weight: metric == .cpu ? app.cpu : Double(app.memory), color: Self.color(i))
        }
        let shown = out.reduce(0) { $0 + $1.weight }
        let total = metric == .cpu ? share.total * 100 * Double(max(1, cores)) : share.total
        if total - shown > total * 0.01 { out.append(.init(id: "", weight: total - shown, color: Theme.ink4.opacity(0.5))) }
        return out
    }

    static func color(_ i: Int) -> Color {
        [Theme.cpu, Theme.gpu, Theme.teal, Theme.amber, Theme.pink][i % 5]
    }
}

/// CPU / 内存：两个小胶囊
private struct MetricPills: View {
    @Binding var metric: AppRankMetric

    var body: some View {
        HStack(spacing: 1) {
            pill(.cpu, "CPU")
            pill(.memory, L("内存"))
        }
        .padding(1.5)
        .background(Capsule().fill(Theme.rail.opacity(0.7)))
    }

    private func pill(_ m: AppRankMetric, _ title: String) -> some View {
        let on = metric == m
        return Button { metric = m } label: {
            Text(title).font(.geist(10, on ? .semibold : .medium)).snapsFontWeight(on: on)
                .foregroundStyle(on ? Theme.onAccent : Theme.ink3)
                .padding(.horizontal, 6).frame(height: 16)
                .background(Capsule().fill(on ? Theme.accent : Color.clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// 分段的胶囊条：一个 Canvas 画完；鼠标停在哪一段就报哪一段的 id（“其他”那段 id 是空的，不报）
struct ShareBar: View {
    struct Segment: Equatable {
        var id: String
        var weight: Double
        var color: Color
    }

    let segments: [Segment]
    @Binding var hovered: String?

    var body: some View {
        GeometryReader { g in
            let frames = layout(width: g.size.width)
            Canvas { ctx, size in
                ctx.clip(to: Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2))
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.rail))
                for (seg, f) in zip(segments, frames) {
                    let dim = hovered != nil && hovered != seg.id
                    ctx.fill(Path(CGRect(x: f.minX, y: 0, width: f.width, height: size.height)),
                             with: .color(seg.color.opacity(dim ? 0.35 : 1)))
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    let id = zip(segments, frames).first { $0.1.minX <= p.x && p.x <= $0.1.maxX }?.0.id
                    hovered = id?.isEmpty == false ? id : nil
                case .ended:
                    hovered = nil
                }
            }
        }
    }

    /// 每段的位置（段与段之间留 1.5 点的缝）
    private func layout(width: CGFloat) -> [CGRect] {
        let total = segments.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return segments.map { _ in .zero } }
        var x: CGFloat = 0
        return segments.map { seg in
            let w = width * CGFloat(seg.weight / total)
            defer { x += w }
            return CGRect(x: x, y: 0, width: max(0, w - 1.5), height: 1)
        }
    }
}

/// 应用的图标；命令行进程画一个终端
struct AppIconView: View {
    let app: AppUsage
    var size: CGFloat = 16

    var body: some View {
        Group {
            if let path = app.appPath {
                Image(nsImage: IconCache.shared.icon(forPath: path)).resizable()
            } else {
                Image(systemName: "terminal").resizable().scaledToFit().padding(size * 0.14).foregroundStyle(Theme.ink3)
            }
        }
        .frame(width: size, height: size)
    }
}

/// 展开后的一行：图标、名字、几个进程、占比的细条、数值；普通应用鼠标停上去有“退出”，点了先问一句
private struct TopAppRow: View {
    let app: AppUsage
    let color: Color
    let value: String
    let fraction: Double
    @Environment(AppModel.self) private var model
    @State private var hover = false
    @State private var quittable = false
    @State private var confirming = false

    var body: some View {
        HStack(spacing: 8) {
            AppIconView(app: app)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(verbatim: app.name).lineLimit(1).truncationMode(.middle)
                    if app.pids.count > 1 {
                        Text(L("\(app.pids.count) 个进程")).font(.uiCaption2).foregroundStyle(Theme.ink4).lineLimit(1)
                    }
                }
                Capsule().fill(color.opacity(0.85)).frame(width: max(3, 120 * CGFloat(min(1, fraction))), height: 3)
            }
            Spacer(minLength: 6)
            if confirming {
                Button(L("退出")) { quit() }
                    .buttonStyle(.plain).font(.uiCaption.weight(.semibold)).foregroundStyle(Theme.danger)
                    .help(L("确认退出 \(app.name)（有没存的内容时，应用自己会问你）"))
                Button(L("取消")) { confirming = false }
                    .buttonStyle(.plain).font(.uiCaption).foregroundStyle(Theme.ink3)
            } else if hover && quittable {
                Button {
                    confirming = true
                } label: {
                    Text("退出").font(.uiCaption).foregroundStyle(Theme.ink2)
                        .padding(.horizontal, 7).frame(height: 18)
                        .background(Capsule().fill(Theme.rail))
                }
                .buttonStyle(.plain)
                .help(L("退出 \(app.name)"))
            }
            Text(value).font(.uiCaption).monospacedDigit().foregroundStyle(Theme.ink2).frame(minWidth: 44, alignment: .trailing)
        }
        .font(.uiCaption)
        .padding(.horizontal, 6)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hover || confirming ? Theme.overlay(0.05) : Color.clear))
        .contentShape(Rectangle())
        .onHover { on in
            hover = on
            // 鼠标停上来才去看它能不能退（要把正在运行的应用列一遍，不在每次刷新时做）
            if on { quittable = AppQuitter.canQuit(app, ownBundleID: model.ownBundleID) }
        }
        .onChange(of: app.id) { _, _ in confirming = false }
    }

    private func quit() {
        confirming = false
        AppQuitter.quit(app, ownBundleID: model.ownBundleID)
    }
}

/// 从排行里退出应用：只退出正在运行的普通应用（有 .app、系统认得的那种），不碰大肥鱼管家自己、访达、程序坞、
/// 安全软件 / VPN / 输入法这些受保护的软件（规则和启动器的“退出所有应用”一样，见 QuitPolicy）。
/// 用的是正常退出（terminate）：应用有没存的内容会自己问你，不强制结束
@MainActor
enum AppQuitter {
    static func running(_ app: AppUsage) -> [NSRunningApplication] {
        guard let path = app.appPath else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.processIdentifier != me && $0.bundleURL?.standardizedFileURL.path == path
        }
    }

    static func canQuit(_ app: AppUsage, ownBundleID: String) -> Bool {
        let list = running(app)
        guard !list.isEmpty else { return false }
        return list.allSatisfy { QuitPolicy.canQuit(bundleID: $0.bundleIdentifier, name: $0.localizedName, ownBundleID: ownBundleID) }
    }

    static func quit(_ app: AppUsage, ownBundleID: String) {
        guard canQuit(app, ownBundleID: ownBundleID) else { return }
        for a in running(app) { a.terminate() }
    }
}
