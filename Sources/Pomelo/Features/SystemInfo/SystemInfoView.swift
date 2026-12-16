import PomeloCore
import SwiftUI

/// “本机信息”页：顶上是这台电脑的概览，下面每个分类一张卡片
struct SystemInfoView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model.systemInfo
        VStack(spacing: 0) {
            ModuleHeader(section: .systemInfo) {
                HStack(spacing: 10) {
                    if m.loading {
                        ProgressView().controlSize(.small)
                            .help(L("正在读固件版本、蓝牙、雷雳、音频和安全状态…"))
                    }
                    TextField("筛选", text: $m.search).textFieldStyle(.roundedBorder).frame(width: 170)
                        .pageSearchField()   // ⌘F
                    Button { m.toggleRevealAll() } label: {
                        Label(m.reveal ? L("隐藏标识") : L("显示标识"), systemImage: m.reveal ? "eye.slash" : "eye")
                    }
                    .buttonStyle(StudioButtonStyle(kind: .secondary))
                    .help(L("序列号、UUID、网卡和蓝牙地址、IP、电脑名、用户名默认打码，截图和共享屏幕时不会带出去"))
                    Button { m.copyReport() } label: {
                        Label(m.copied == "report" ? L("已复制") : L("复制报告"), systemImage: m.copied == "report" ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(StudioButtonStyle(kind: .secondary))
                    .disabled(m.report == nil)
                    .help(L("把整份信息复制成文字；标识按页面上现在的样子，打着码的就是打着码的"))
                    Button { m.refresh() } label: { Label(L("刷新"), systemImage: "arrow.clockwise") }
                        .buttonStyle(StudioButtonStyle(kind: .secondary))
                        .disabled(m.loading)
                }
                // 按钮上的字不截断：地方不够时让左边那行说明去省略
                .fixedSize()
            }
            if let report = m.report {
                GeometryReader { geo in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            SystemOverviewCard(overview: report.overview)
                            let sections = m.visibleSections
                            if sections.isEmpty {
                                Text(L("没有带“\(m.search)”的信息")).font(.uiBody).foregroundStyle(Theme.ink3)
                                    .frame(maxWidth: .infinity).padding(.vertical, 40)
                            } else {
                                SystemInfoColumns(sections: sections, width: geo.size.width - 48)
                            }
                            FooterNote(L("这些都是从本机读的（sysctl、IORegistry、system_profiler），不联网、不上传。序列号、UUID、网卡和蓝牙地址、IP、电脑名、用户名默认打码：点“显示标识”全部显示，或者把鼠标移到那一行上单独点开；复制出去的标识不会进剪贴板历史。Wi-Fi 的网络名称要有定位权限系统才给，大肥鱼管家没有申请，所以不显示。"))
                        }
                        .padding(24)
                    }
                }
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在读取本机信息…").font(.uiCallout).foregroundStyle(Theme.ink3)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .whileOnScreen { m.setVisible($0) }
    }
}

// MARK: - 概览

private struct SystemOverviewCard: View {
    @Environment(AppModel.self) private var model
    let overview: SysInfoOverview

    var body: some View {
        let m = model.systemInfo
        let serial = overview.serial.map { SysInfoItem("hardware.serial", L("序列号"), $0, sensitive: true) }
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Theme.accent.opacity(0.16))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.accent.opacity(0.28), lineWidth: 1))
                    .frame(width: 64, height: 64)
                    .overlay(Image(systemName: overview.symbol).font(.system(size: 30, weight: .regular)).foregroundStyle(Theme.accent))
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: overview.modelName).font(.geist(22, .semibold)).tracking(-0.4)
                        .lineLimit(1).minimumScaleFactor(0.7).textSelection(.enabled)
                    Text(verbatim: "\(overview.modelIdentifier) · \(overview.osVersion) (\(overview.osBuild))")
                        .font(.uiCallout).foregroundStyle(Theme.ink3).lineLimit(1).textSelection(.enabled)
                }
                Spacer(minLength: 0)
            }
            // 六格放得下就一排，放不下拆成两排
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { tiles(serial, m) }
                VStack(spacing: 10) {
                    HStack(spacing: 10) { chipTile; memoryTile; storageTile }
                    HStack(spacing: 10) { systemTile; uptimeTile; serialTile(serial, m) }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard()
    }

    @ViewBuilder
    private func tiles(_ serial: SysInfoItem?, _ m: SystemInfoModel) -> some View {
        chipTile
        memoryTile
        storageTile
        systemTile
        uptimeTile
        serialTile(serial, m)
    }

    private var chipTile: some View {
        OverviewTile(symbol: "cpu", color: Theme.cpu, title: L("芯片"), value: overview.chip.replacingOccurrences(of: "Apple ", with: ""))
    }

    private var memoryTile: some View {
        OverviewTile(symbol: "memorychip", color: Theme.memory, title: L("内存"), value: ByteFormat.memory(overview.memoryBytes))
    }

    private var storageTile: some View {
        OverviewTile(symbol: "internaldrive", color: Theme.disk, title: L("启动盘"),
                     value: overview.storageBytes > 0 ? ByteFormat.string(overview.storageBytes) : "—")
    }

    private var systemTile: some View {
        OverviewTile(symbol: "apple.logo", color: Theme.mist, title: L("系统"), value: overview.osVersion)
    }

    /// 已运行多久：自己每分钟走一下，不用重读
    private var uptimeTile: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            OverviewTile(symbol: "clock", color: Theme.amber, title: L("已运行"),
                         value: overview.bootTime.map { SysInfoText.duration(context.date.timeIntervalSince($0)) } ?? "—")
        }
    }

    @ViewBuilder
    private func serialTile(_ serial: SysInfoItem?, _ m: SystemInfoModel) -> some View {
        if let serial {
            let shown = m.isRevealed(serial)
            Button {
                if shown { m.copy(serial) } else { m.toggleReveal(serial) }
            } label: {
                OverviewTile(symbol: m.copied == serial.key ? "checkmark" : (shown ? "number" : "eye"), color: Theme.purple, title: L("序列号"),
                             value: serial.display(reveal: shown), mono: true)
            }
            .buttonStyle(.plain)
            .help(shown ? L("点一下复制") : L("点一下显示"))
        } else {
            OverviewTile(symbol: "number", color: Theme.purple, title: L("序列号"), value: "—")
        }
    }
}

private struct OverviewTile: View {
    let symbol: String
    let color: Color
    let title: String
    let value: String
    var mono = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                // 图标高矮不一（眼睛比别的扁）：给一样大的框，几格的标题才在一条线上
                Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(color).frame(width: 13, height: 13)
                Text(verbatim: title).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
            }
            Text(verbatim: value)
                .font(mono ? .geistMono(15, .medium) : .geist(17, .semibold)).monospacedDigit()
                .frame(height: 22, alignment: .leading)
                .foregroundStyle(value == "—" ? Theme.ink3 : Theme.ink)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(12)
        .frame(minWidth: 118, maxWidth: .infinity, alignment: .leading)
        // 半透明：背景的星空透得过来
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface.opacity(0.62)))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - 分类卡片

/// 卡片高矮不一：分成几列各排各的（瀑布流），不是按行对齐留一堆空
private struct SystemInfoColumns: View {
    let sections: [SysInfoSection]
    let width: CGFloat

    static let spacing: CGFloat = 14

    /// 够宽就多放几列；一列至少 400 宽
    static func columnCount(width: CGFloat) -> Int {
        max(1, min(3, Int((width + spacing) / (400 + spacing))))
    }

    /// 按估出来的高度，每张卡片放进现在最矮的那一列（顺序基本还是从上到下、从左到右）
    static func distribute(_ sections: [SysInfoSection], columns: Int) -> [[SysInfoSection]] {
        var out = [[SysInfoSection]](repeating: [], count: max(1, columns))
        var heights = [Double](repeating: 0, count: max(1, columns))
        for section in sections {
            let target = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            out[target].append(section)
            heights[target] += 62 + Double(section.rowCount) * 27 + Double(section.blocks.count) * 34
        }
        return out
    }

    var body: some View {
        let columns = Self.distribute(sections, columns: Self.columnCount(width: width))
        HStack(alignment: .top, spacing: Self.spacing) {
            ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                VStack(spacing: Self.spacing) {
                    ForEach(column) { SystemInfoCard(section: $0) }
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
    }
}

private extension SysInfoSection.Kind {
    /// 卡片图标的颜色（只是好认，不表示状态）
    var color: Color {
        switch self {
        case .hardware: return Theme.whale
        case .software: return Theme.mist
        case .processor: return Theme.cpu
        case .memory: return Theme.memory
        case .graphics: return Theme.gpu
        case .storage: return Theme.disk
        case .network: return Theme.download
        case .power: return Theme.battery
        case .security: return Theme.seaweed
        case .bluetooth: return Theme.sky
        case .usb: return Theme.orange
        case .thunderbolt: return Theme.amber
        case .audio: return Theme.pink
        case .camera: return Theme.cyan
        }
    }
}

private struct SystemInfoCard: View {
    @Environment(AppModel.self) private var model
    let section: SysInfoSection

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                SymbolTile(symbol: section.kind.symbol, size: 30, color: section.kind.color)
                Text(verbatim: section.title).font(.geist(15, .semibold))
                Spacer(minLength: 0)
            }
            if !section.items.isEmpty { rows(section.items) }
            ForEach(section.blocks) { block in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        // 设备、卷宗的名字里带着人名的，没点“显示标识”时那一段是圆点
                        Text(verbatim: block.displayTitle(reveal: model.systemInfo.reveal)).font(.geist(13, .semibold))
                            .lineLimit(1).truncationMode(.middle)
                            .help(block.displayTitle(reveal: model.systemInfo.reveal))
                        if let badge = block.badge { Pill(text: badge) }
                        Spacer(minLength: 0)
                    }
                    rows(block.items)
                }
                .padding(.top, 8)
                // 每一小块上面一条细线，和上一块分开
                .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard()
    }

    private func rows(_ items: [SysInfoItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { SystemInfoRow(item: $0) }
        }
    }
}

/// 一行：名称 · 值；鼠标移上去出现“显示 / 复制”
private struct SystemInfoRow: View {
    @Environment(AppModel.self) private var model
    let item: SysInfoItem
    @State private var hover = false

    var body: some View {
        let m = model.systemInfo
        let shown = m.isRevealed(item)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: item.displayLabel(reveal: shown)).font(.uiCallout).foregroundStyle(Theme.ink3)
                .lineLimit(2).multilineTextAlignment(.leading)
                .frame(width: 150, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let tone = item.tone {
                    Circle().fill(tone == .good ? Theme.ok : Theme.warn).frame(width: 6, height: 6)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 }
                }
                Text(verbatim: item.display(reveal: shown))
                    .font(item.sensitive ? .geistMono(12) : .uiCallout).monospacedDigit()
                    .foregroundStyle(item.sensitive && !shown ? Theme.ink3 : Theme.ink)
                    .lineLimit(3).multilineTextAlignment(.leading)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                if item.hasMask {
                    Button { m.toggleReveal(item) } label: { Image(systemName: shown ? "eye.slash" : "eye") }
                        .help(shown ? L("打码") : L("显示"))
                        .disabled(m.reveal)
                }
                Button { m.copy(item) } label: { Image(systemName: m.copied == item.key ? "checkmark" : "doc.on.doc") }
                    .help(L("复制"))
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Theme.ink3)
            // 一直占着位置，只是平时看不见：出现 / 消失时这一行不会左右跳
            .opacity(hover || m.copied == item.key ? 1 : 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .contextMenu {
            Button(L("复制")) { m.copy(item) }
            Button(L("复制“\(item.displayLabel(reveal: shown))：值”")) {
                m.copy(SysInfoItem(item.key, item.label, "\(item.label): \(item.value)", sensitive: item.hasMask))
            }
            if item.hasMask, !m.reveal {
                Button(shown ? L("打码") : L("显示")) { m.toggleReveal(item) }
            }
        }
    }
}
