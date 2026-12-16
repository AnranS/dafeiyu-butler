import PomeloCore
import SwiftUI

/// “测速”页：磁盘读写速度 + 网速
struct SpeedTestView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.speedTest
        VStack(spacing: 0) {
            ModuleHeader(section: .speedTest)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 400), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                        DiskSpeedCard()
                        NetworkSpeedCard()
                    }
                    SpeedHistorySection()
                    FooterNote(L("磁盘测速在所选磁盘上写一个临时文件（启动盘写在系统的临时文件夹里），读写都绕过系统缓存，写入的计时包含真正落盘，测完立刻删除；测试期间这块磁盘会很忙。网络测速用 macOS 自带的 networkQuality 和苹果的测速服务，最长 20 秒，会用掉几百 MB 到几 GB 流量（按流量计费的网络慎用）。默认连“就近节点”：下载、延迟和响应能力连测速域名就近解析到的国内 CDN 节点；这些节点不收大的上传，上传仍交给苹果分配的节点。选“苹果分配”就照苹果下发的配置，所有连接都去它指定的那一个节点（在国内常常分到东京，延迟要高得多）。就近节点没测成时自动改用苹果分配的节点。响应能力是网络忙的时候每分钟能完成多少次往返（RPM），越高越不卡：1000 以上为高，300 到 1000 为中，300 以下为低。"))
                }
                .padding(24)
            }
        }
        .onAppear { m.appear() }
    }
}

// MARK: - 磁盘

private struct DiskSpeedCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model.speedTest
        let fits = m.fits(m.size, on: m.selectedVolume)
        VStack(alignment: .leading, spacing: 14) {
            CardHeader(symbol: "internaldrive", color: Theme.disk, title: L("磁盘测速"), detail: L("顺序读写和 4K 随机读写")) {
                if m.diskRunning {
                    Button { m.stopDisk() } label: { Label(L("停止"), systemImage: "stop.fill") }
                        .buttonStyle(StudioButtonStyle(kind: .secondary))
                } else {
                    Button { m.startDisk() } label: { Label(L("开始测速"), systemImage: "play.fill") }
                        .buttonStyle(StudioButtonStyle(kind: .primary))
                        .disabled(!fits)
                }
            }
            HStack(spacing: 10) {
                Picker(L("磁盘"), selection: $m.volumeID) {
                    ForEach(m.volumes) { v in
                        Text(L("\(v.name)（可用 \(ByteFormat.string(v.free))）")).tag(v.id)
                    }
                }
                .labelsHidden()
                .fixedSize()
                LeafTabs(options: DiskSpeedTest.sizes.map { ($0, SpeedText.size($0)) }, selection: $m.size, itemWidth: 64)
                Spacer(minLength: 0)
            }
            .disabled(m.diskRunning)
            if !fits, let v = m.selectedVolume {
                Text(L("空间不够：测 \(SpeedText.size(m.size)) 需要留出 \(ByteFormat.string(DiskSpeedTest.requiredSpace(size: m.size, total: v.total)))，这块磁盘只剩 \(ByteFormat.string(v.free))。换小一点的大小。"))
                    .font(.uiCaption).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
            }
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    tile(.seqWrite)
                    tile(.seqRead)
                }
                GridRow {
                    tile(.randomWrite)
                    tile(.randomRead)
                }
            }
            footer
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard()
    }

    private func value(_ phase: DiskSpeedTest.Phase) -> (Double?, Bool) {
        let m = model.speedTest
        if m.diskRunning {
            if let done = m.diskPartial[phase] { return (done, false) }
            if let p = m.diskProgress, p.phase == phase { return (p.mbps > 0 ? p.mbps : nil, true) }
            return (nil, false)
        }
        guard let r = m.diskResult else { return (nil, false) }
        switch phase {
        case .seqWrite: return (r.seqWrite, false)
        case .seqRead: return (r.seqRead, false)
        case .randomWrite: return (r.randomWrite, false)
        case .randomRead: return (r.randomRead, false)
        }
    }

    private func tile(_ phase: DiskSpeedTest.Phase) -> some View {
        let (v, live) = value(phase)
        let random = phase == .randomWrite || phase == .randomRead
        let write = phase == .seqWrite || phase == .randomWrite
        return SpeedTile(title: phase.title, symbol: write ? "arrow.down.to.line" : "arrow.up.to.line",
                         color: write ? Theme.diskWrite : Theme.disk,
                         value: v.map(SpeedText.disk) ?? "—",
                         caption: random ? v.map { L("\(Int(DiskSpeedResult.iops($0)).formatted()) 次/秒") } : nil,
                         live: live)
    }

    @ViewBuilder
    private var footer: some View {
        let m = model.speedTest
        if m.diskRunning, let p = m.diskProgress {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("正在测\(p.phase.title)… \(Int((p.fraction * 100).rounded()))%")).font(.uiCaption).foregroundStyle(Theme.ink2)
                MeterBar(fraction: p.fraction, color: Theme.disk)
            }
        } else if let e = m.diskError {
            Label(e, systemImage: "exclamationmark.triangle.fill")
                .font(.uiCaption).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
        } else if let r = m.diskResult {
            Text(L("\(r.volumeName) · 测试文件 \(SpeedText.size(r.sizeBytes)) · \(r.date.formatted(date: .abbreviated, time: .shortened))"))
                .font(.uiCaption).foregroundStyle(Theme.ink3)
        } else {
            Text(L("大约 10 秒；测试文件越大，结果越接近持续读写的速度。"))
                .font(.uiCaption).foregroundStyle(Theme.ink3)
        }
    }
}

// MARK: - 网络

private struct NetworkSpeedCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.speedTest
        let r = m.netRunning ? nil : m.netResult
        VStack(alignment: .leading, spacing: 14) {
            CardHeader(symbol: "network", color: Theme.download, title: L("网络测速"), detail: L("下载、上传和网络响应能力")) {
                if m.netRunning {
                    Button { m.stopNetwork() } label: { Label(L("停止"), systemImage: "stop.fill") }
                        .buttonStyle(StudioButtonStyle(kind: .secondary))
                } else {
                    Button { m.startNetwork() } label: { Label(L("开始测速"), systemImage: "play.fill") }
                        .buttonStyle(StudioButtonStyle(kind: .primary))
                        .disabled(!NetworkSpeedTest.isAvailable)
                }
            }
            // 不在这里判断系统支不支持就近节点（NetworkSpeedTest.supportsNearby 第一次要跑一下 networkQuality -h，
            // 在主线程上等它时 RunLoop 会转起来、重新进到这个 body 里，一次性初始化被重入会直接崩）。
            // 支持的最低系统（macOS 14）都有要用的参数；真不支持时测速自己改用苹果分配的节点
            HStack(spacing: 10) {
                Text("测速节点").font(.uiCallout).foregroundStyle(Theme.ink2)
                LeafTabs(options: NetworkSpeedServer.allCases.map { ($0, $0.title) },
                         selection: Binding(get: { m.server }, set: { m.server = $0 }), itemWidth: L10n.isEnglish ? 104 : 76)
                    .help(L("就近节点：下载和延迟连国内就近的 CDN 节点，上传仍交给苹果分配的节点。苹果分配：全部连苹果指定的那一个节点（常常在东京）"))
                Spacer(minLength: 0)
            }
            .disabled(m.netRunning)
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    SpeedTile(title: L("下载"), symbol: "arrow.down", color: Theme.download,
                              value: r.map { SpeedText.network($0.download) } ?? "—", caption: r?.downloadServerTitle, live: m.netRunning)
                    SpeedTile(title: L("上传"), symbol: "arrow.up", color: Theme.upload,
                              value: r.map { SpeedText.network($0.upload) } ?? "—", caption: r?.appleEndpointTitle, live: m.netRunning)
                }
                GridRow {
                    SpeedTile(title: L("响应能力"), symbol: "waveform.path.ecg", color: Theme.seaweed,
                              value: r?.responsiveness.map { "\(NetworkSpeedTest.Grade(rpm: $0).title) · \(Int($0.rounded())) RPM" } ?? "—",
                              caption: r?.loadedLatency.map { L("忙时延迟 \(Int($0.rounded())) 毫秒") }, live: false)
                    SpeedTile(title: L("空闲延迟"), symbol: "timer", color: Theme.mist,
                              value: r?.idleLatency.map { L("\(Int($0.rounded())) 毫秒") } ?? "—",
                              caption: r?.interfaceTitle.map { L("通过 \($0)") }, live: false)
                }
            }
            footer
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard()
    }

    @ViewBuilder
    private var footer: some View {
        let m = model.speedTest
        if m.netRunning, let start = m.netStartedAt {
            TimelineView(.periodic(from: start, by: 0.5)) { ctx in
                let t = ctx.date.timeIntervalSince(start)
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("\(stageText(m.netStage))… \(Int(t)) 秒")).font(.uiCaption).foregroundStyle(Theme.ink2)
                    MeterBar(fraction: min(0.97, t / Double(SpeedTestModel.netSeconds)), color: Theme.download)
                }
            }
        } else if let e = m.netError {
            Label(e, systemImage: "exclamationmark.triangle.fill")
                .font(.uiCaption).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
        } else if let r = m.netResult {
            VStack(alignment: .leading, spacing: 4) {
                if r.fellBack == true {
                    Label(L("就近节点没测成，这次用的是苹果分配的节点"), systemImage: "exclamationmark.triangle.fill")
                        .font(.uiCaption).foregroundStyle(Theme.warn)
                }
                Text(L("测于 \(r.date.formatted(date: .abbreviated, time: .shortened))")).font(.uiCaption).foregroundStyle(Theme.ink3)
                    .help(r.appleEndpoint.map { L("苹果分配的节点：\($0)") } ?? "")
            }
        } else if !NetworkSpeedTest.isAvailable {
            Text(NetworkSpeedError.unavailable.message).font(.uiCaption).foregroundStyle(Theme.warn)
        } else {
            Text(L("最长 20 秒，会用掉几百 MB 到几 GB 流量。")).font(.uiCaption).foregroundStyle(Theme.ink3)
        }
    }
}

extension NetworkSpeedCard {
    /// 测速时的那一行：正在连哪里、测什么
    fileprivate func stageText(_ stage: NetworkSpeedTest.Stage?) -> String {
        switch stage {
        case .nearbyDownload: return L("正在连就近节点，测下载和延迟")
        case .appleUpload: return L("正在连苹果分配的节点，测上传")
        case .fallback: return L("就近节点没测成，改连苹果分配的节点，同时测下载和上传")
        case .apple: return L("正在连苹果分配的节点，同时测下载和上传")
        case nil: return L("正在准备")
        }
    }
}

// MARK: - 历史

private struct SpeedHistorySection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let h = model.speedTest.history
        if !h.disk.isEmpty || !h.network.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("最近的结果").font(.geist(15, .semibold))
                    Spacer()
                    Button(L("清空")) { model.speedTest.clearHistory() }
                        .buttonStyle(StudioButtonStyle(kind: .quiet))
                }
                VStack(spacing: 0) {
                    ForEach(Array(merged(h).prefix(12).enumerated()), id: \.offset) { i, row in
                        if i > 0 { Divider().overlay(Theme.line) }
                        HStack(spacing: 12) {
                            Image(systemName: row.symbol).foregroundStyle(row.color).frame(width: 18)
                            Text(row.title).font(.uiCallout).lineLimit(1)
                            Spacer(minLength: 12)
                            Text(row.detail).font(.geistMono(11.5)).foregroundStyle(Theme.ink2).lineLimit(1)
                            Text(row.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.uiCaption).foregroundStyle(Theme.ink3).frame(width: 130, alignment: .trailing)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                    }
                }
                .studioCard(cornerRadius: 14)
            }
        }
    }

    private struct Row {
        var date: Date
        var symbol: String
        var color: Color
        var title: String
        var detail: String
    }

    private func merged(_ h: SpeedTestModel.History) -> [Row] {
        let disk = h.disk.map {
            Row(date: $0.date, symbol: "internaldrive", color: Theme.disk, title: L("\($0.volumeName) · \(SpeedText.size($0.sizeBytes))"),
                detail: L("写 \(SpeedText.disk($0.seqWrite)) · 读 \(SpeedText.disk($0.seqRead))"))
        }
        let net = h.network.map {
            Row(date: $0.date, symbol: "network", color: Theme.download,
                title: [$0.interfaceTitle ?? L("网络"), $0.downloadServerTitle].joined(separator: " · "),
                detail: "↓ \(SpeedText.network($0.download)) · ↑ \(SpeedText.network($0.upload))" + ($0.responsiveness.map { " · \(Int($0.rounded())) RPM" } ?? ""))
        }
        return (disk + net).sorted { $0.date > $1.date }
    }
}

// MARK: - 组件

private struct CardHeader<Trailing: View>: View {
    let symbol: String
    let color: Color
    let title: String
    let detail: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            SymbolTile(symbol: symbol, size: 34, color: color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.geist(15, .semibold))
                Text(detail).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
            }
            Spacer(minLength: 8)
            trailing()
        }
    }
}

private struct SpeedTile: View {
    let title: String
    let symbol: String
    let color: Color
    let value: String
    let caption: String?
    let live: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(color)
                Text(title).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
                if live { ProgressView().controlSize(.mini) }
            }
            Text(value)
                .font(.geist(21, .semibold)).monospacedDigit()
                .foregroundStyle(value == "—" ? Theme.ink3 : Theme.ink)
                .lineLimit(1).minimumScaleFactor(0.7)
                .contentTransition(.numericText())
            Text(caption ?? " ").font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 半透明：背景的星空透得过来
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface.opacity(0.62)))
        .animation(.easeOut(duration: 0.2), value: value)
    }
}
