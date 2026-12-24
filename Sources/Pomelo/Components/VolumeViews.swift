import AppKit
import PomeloCore
import SwiftUI

// 外置硬盘、U 盘、SD 卡、网络共享：容量条和几种大小的行

extension VolumeInfo {
    var symbol: String {
        switch kind {
        case .startup, .internalDisk: "internaldrive"
        case .external: isSDCard ? "sdcard" : "externaldrive"
        case .network: "externaldrive.connected.to.line.below"
        case .diskImage: "opticaldiscdrive"
        }
    }

    /// 快满了：条和数字变红
    var usageColor: Color { isLow || usedFraction > 0.92 ? Theme.danger : Theme.disk }
}

/// 容量条：已用部分上色，快满时变红
struct VolumeUsageBar: View {
    let volume: VolumeInfo
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.rail)
                Capsule().fill(Theme.fill(volume.usageColor))
                    .frame(width: volume.used > 0 ? max(height, geo.size.width * CGFloat(volume.usedFraction)) : 0)
                    .animation(Motion.easeSlow, value: Int((volume.usedFraction * 1000).rounded()))
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel(Text(volume.name))
        .accessibilityValue(Text("剩余 \(volume.freePercent)%"))
    }
}

/// 侧边栏里的一小块：名字、已用百分比、容量条、可用 / 总量（和上面启动盘那一块同一个样式）
struct VolumeCompactRow: View {
    let volume: VolumeInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: volume.symbol).font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.textSecondary)
                Text(volume.name).font(.geist(11, .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text("\(Int((volume.usedFraction * 100).rounded()))%")
                    .font(.geistMono(11)).foregroundStyle(volume.isLow ? Theme.danger : Theme.textSecondary)
            }
            VolumeUsageBar(volume: volume, height: 5)
            Text("可用 \(ByteFormat.string(volume.free)) / \(ByteFormat.string(volume.total))")
                .font(.geist(10.5)).foregroundStyle(Theme.textSecondary).lineLimit(1)
        }
        .help(L("\(volume.name)：\(volume.summary)，剩余 \(volume.freePercent)%"))
    }
}

/// 侧边栏里外置硬盘的一行：名字、可用空间、已用百分比和一条细的容量条（比启动盘那一块矮一半，给页面列表腾地方）
struct VolumeMiniRow: View {
    let volume: VolumeInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: volume.symbol).font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.textSecondary)
                Text(volume.name).font(.geist(11, .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(ByteFormat.string(volume.free)).font(.geist(10.5)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                Text("\(Int((volume.usedFraction * 100).rounded()))%")
                    .font(.geistMono(11)).foregroundStyle(volume.isLow ? Theme.danger : Theme.textSecondary)
            }
            VolumeUsageBar(volume: volume, height: 3)
        }
        .help(L("\(volume.name)：\(volume.summary)，可用 \(ByteFormat.string(volume.free)) / \(ByteFormat.string(volume.total))，剩余 \(volume.freePercent)%"))
    }
}

/// 菜单栏面板里的一行：名字、剩余百分比、可用空间、容量条
struct VolumePanelRow: View {
    let volume: VolumeInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Label(volume.name, systemImage: volume.symbol).font(.uiCaption.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Text(L("剩余 \(volume.freePercent)%")).font(.uiCaption).foregroundStyle(Theme.ink3).fixedSize()
                Spacer(minLength: 4)
                Text("可用 \(ByteFormat.string(volume.free))")
                    .font(.uiCaption.weight(.semibold)).foregroundStyle(volume.usageColor).fixedSize()
            }
            VolumeUsageBar(volume: volume, height: 5)
        }
        .help(L("\(volume.name)：\(volume.summary)，共 \(ByteFormat.string(volume.total))"))
    }
}

/// 空间透镜首页的“其他磁盘”：每个盘一行，能直接分析、在访达里打开、推出
struct VolumeListCard: View {
    @Environment(AppModel.self) private var model
    let volumes: [VolumeInfo]
    let analyze: (VolumeInfo) -> Void
    @State private var ejecting: Set<String> = []
    @State private var ejectFailure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Eyebrow(text: L("其他磁盘"))
            ForEach(volumes) { v in
                row(v)
                if v.id != volumes.last?.id { Divider().overlay(Theme.line) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 6)
        .studioCard()
        .alert("无法推出", isPresented: Binding(get: { ejectFailure != nil }, set: { if !$0 { ejectFailure = nil } })) {
            Button("好") { ejectFailure = nil }
        } message: {
            Text(ejectFailure ?? "")
        }
    }

    private func row(_ v: VolumeInfo) -> some View {
        HStack(spacing: 12) {
            Image(systemName: v.symbol).font(.system(size: 19)).foregroundStyle(v.usageColor).frame(width: 28)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(v.name).font(.uiCallout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(v.summary).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1).layoutPriority(-1)
                    Spacer(minLength: 8)
                    Text("可用 \(ByteFormat.string(v.free))")
                        .font(.uiCallout.weight(.semibold)).foregroundStyle(v.isLow ? Theme.danger : Theme.ink).fixedSize()
                    Text(L("共 \(ByteFormat.string(v.total)) · 剩余 \(v.freePercent)%"))
                        .font(.uiCaption).foregroundStyle(Theme.ink3).fixedSize()
                }
                VolumeUsageBar(volume: v, height: 5)
            }
            Button("分析") { analyze(v) }
                .help(L("看看“\(v.name)”里是什么占了空间"))
            Menu {
                Button("在访达中显示") { NSWorkspace.shared.open(URL(fileURLWithPath: v.mountPath, isDirectory: true)) }
                if v.isEjectable {
                    Button("推出") { eject(v) }.disabled(ejecting.contains(v.id))
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多操作")
        }
        .padding(.vertical, 10)
    }

    /// 推出要等磁盘把缓存写完，可能好几秒，放在后台；有文件还开着时系统会拒绝
    private func eject(_ v: VolumeInfo) {
        ejecting.insert(v.id)
        let url = URL(fileURLWithPath: v.mountPath, isDirectory: true)
        let name = v.name
        Task.detached(priority: .userInitiated) {
            var failure: String?
            do { try NSWorkspace.shared.unmountAndEjectDevice(at: url) } catch {
                failure = L("“\(name)”可能还有文件正在使用：\(error.localizedDescription)")
            }
            await MainActor.run { [failure] in
                ejecting.remove(v.id)
                ejectFailure = failure
                model.refreshVolumes()
            }
        }
    }
}
