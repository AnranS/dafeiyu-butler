import DafeiyuFanKit
import PomeloCore
import SwiftUI

/// 菜单栏面板、监控页里的风扇控制：一排模式（自动 / 静音 / 均衡 / 强力散热 / 手动），下面一句话说现在在做什么；
/// 手动模式下多出每台风扇的滑杆。服务不能用时模式变灰，给出原因和去哪里处理。
/// 没有风扇的 Mac、装不了服务的构建（临时签名的发布版）上什么都不显示（见 FanControlModel.showsControls）。
struct FanControlBar: View {
    let fans: FanControlModel
    /// 菜单栏面板里字小一号
    var compact = false
    /// 上面那行“风扇控制”标题（菜单栏面板、监控页里风扇卡片下面直接放模式时不要：上面已经有风扇了；
    /// 不要标题时设置按钮挪到说明那一行最后，过热保护看说明的红字）
    var showsHeader = true
    /// 打开 设置 › 风扇
    var openSettings: () -> Void = {}

    var body: some View {
        if fans.showsControls {
            VStack(alignment: .leading, spacing: compact ? 7 : 9) {
                if showsHeader { header }
                // 铺满整行：每一格一样宽
                GeometryReader { geo in
                    let modes = fans.availableModes
                    LeafTabs(options: modes.map { ($0, compact ? $0.shortTitle : $0.title) },
                             selection: Binding(get: { fans.mode }, set: { fans.setMode($0) }),
                             itemWidth: floor((geo.size.width - 5) / CGFloat(max(1, modes.count))),
                             accentThumb: true)
                }
                .frame(height: 29)
                .disabled(!fans.isAvailable)
                .opacity(fans.isAvailable ? 1 : 0.5)
                if fans.isAvailable, fans.mode == .manual {
                    FanManualSliders(fans: fans, compact: compact)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(fans.caption)
                        .foregroundStyle(captionColor)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let action = fixAction {
                        Button(action.title, action: action.run)
                            .controlSize(.small)
                    }
                    if !showsHeader { settingsButton }
                }
                .font(compact ? .uiCaption2 : .uiCaption)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            SpinningFan(spinning: fans.mode != .auto || fans.fans.contains { $0.actual > 0 }, size: compact ? 11 : 13)
            Text("风扇控制").font(compact ? .uiCallout.weight(.semibold) : .uiCaption.weight(.semibold))
            if fans.overriding {
                Text("过热保护").font(.uiCaption2.weight(.semibold)).foregroundStyle(Theme.danger)
            }
            Spacer()
            settingsButton
        }
    }

    private var settingsButton: some View {
        Button(action: openSettings) {
            Image(systemName: "slider.horizontal.3")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.ink3)
        .help(L("设置 › 风扇：服务、曲线、交还时间"))
    }

    private var captionColor: Color {
        if fans.overriding { return Theme.danger }
        if !fans.isAvailable || fans.errorMessage != nil { return Theme.warn }
        return Theme.ink3
    }

    /// 不能用时给一个去处理的按钮
    private var fixAction: (title: String, run: () -> Void)? {
        switch fans.availability {
        case .needsApproval: return (L("去允许"), { fans.openApproval() })
        case .needsInstall, .failed: return (L("去设置"), openSettings)
        default: return fans.errorMessage == nil ? nil : (L("去设置"), openSettings)
        }
    }
}
