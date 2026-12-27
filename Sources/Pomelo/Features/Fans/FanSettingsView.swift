import DafeiyuFanKit
import PomeloCore
import SwiftUI

/// 设置 › 风扇：服务的安装和状态、模式、曲线编辑、手动转速、多久交还给 macOS、有哪些保护
struct FanSettingsForm: View {
    @Environment(AppModel.self) private var model
    /// 曲线区在看哪条曲线
    @State private var curveTab: FanMode?

    var body: some View {
        let fans = model.fanControl
        Form {
            FanServiceSection(fans: fans)
            if fans.hasFans {
                modeSection(fans)
                curveSection(fans)
                manualSection(fans)
            } else {
                Section("模式") {
                    Text("这台 Mac 没有风扇（被动散热），没什么可调的。").foregroundStyle(Theme.ink3)
                }
            }
            safetySection
        }
        .onAppear { fans.refreshService() }
    }

    // MARK: 模式

    private func modeSection(_ fans: FanControlModel) -> some View {
        Section("模式") {
            LabeledContent("现在用") {
                LeafTabs(options: FanMode.allCases.map { ($0, $0.title) },
                         selection: Binding(get: { fans.mode }, set: { fans.setMode($0) }))
                    .disabled(!fans.isAvailable)
                    .opacity(fans.isAvailable ? 1 : 0.5)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(fans.mode.detail)
                Text(fans.caption)
                    .foregroundStyle(fans.overriding ? Theme.danger : fans.errorMessage != nil || !fans.isAvailable ? Theme.warn : Theme.ink3)
            }
            .font(.uiCaption)
            ForEach(fans.fans) { f in
                LabeledContent {
                    HStack(spacing: 10) {
                        MeterBar(fraction: FanMath.percent(rpm: f.actual, limits: f.limits) / 100, color: Theme.fan, height: 5)
                            .frame(width: 120)
                        Text("\(Int(f.actual)) RPM").monospacedDigit().frame(width: 76, alignment: .trailing)
                    }
                } label: {
                    HStack(spacing: 6) {
                        SpinningFan(spinning: f.actual > 0, size: 13)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("风扇 \(f.index + 1)")
                            Text("\(Int(f.min)) – \(Int(f.max)) RPM").font(.uiCaption2).foregroundStyle(Theme.ink3)
                        }
                    }
                }
            }
        }
    }

    // MARK: 曲线

    private func curveSection(_ fans: FanControlModel) -> some View {
        let shown = curveTab ?? (fans.mode.isCurve ? fans.mode : .custom)
        let editable = shown == .custom
        return Section {
            LabeledContent("查看") {
                LeafTabs(options: [FanMode.quiet, .balanced, .performance, .custom].map { ($0, $0.title) },
                         selection: Binding(get: { shown }, set: { curveTab = $0 }))
            }
            FanCurveEditor(curve: fans.curve(for: shown), editable: editable, current: fans.hottest) { fans.setCustomCurve($0) }
                .frame(height: 200)
                .padding(.vertical, 4)
            HStack(spacing: 8) {
                Text(editable ? L("拖动点改位置，点空白处加点（最多 8 个），点一下某个点可以输入准确数值或删掉它。")
                              : L("预设曲线不能改；复制成自定义曲线后可以在它的基础上调。"))
                    .font(.uiCaption).foregroundStyle(Theme.ink3)
                Spacer()
                if editable {
                    Menu("从预设开始") {
                        ForEach([FanMode.quiet, .balanced, .performance], id: \.self) { m in
                            Button(m.title) { fans.setCustomCurve(fans.curve(for: m)) }
                        }
                    }
                    .fixedSize()
                } else {
                    Button("复制成自定义") {
                        fans.copyToCustom(shown)
                        curveTab = .custom
                    }
                }
                if shown != fans.mode {
                    Button("用这条曲线") { fans.setMode(shown) }
                        .disabled(!fans.isAvailable)
                }
            }
        } header: {
            Text("曲线")
        } footer: {
            FooterNote(L("横轴是最热的 CPU / GPU 温度，纵轴 0% 是风扇的最低转速、100% 是最高转速。每 2 秒看一次温度：升温时跟得快，降温时慢慢降，温度在 3°C 以内来回不改转速，免得风扇忽快忽慢。"))
        }
    }

    // MARK: 手动

    private func manualSection(_ fans: FanControlModel) -> some View {
        @Bindable var fans = fans
        return Section {
            FanManualSliders(fans: fans)
            if fans.mode != .manual {
                HStack {
                    Text("切到手动模式后按这里的转速转").font(.uiCaption).foregroundStyle(Theme.ink3)
                    Spacer()
                    Button("用手动模式") { fans.setMode(.manual) }.disabled(!fans.isAvailable)
                }
            }
            LabeledContent {
                LeafTabs(options: [(FanHandBackDelay.quarter, L("15 分钟")), (.half, L("30 分钟")), (.hour, L("1 小时")), (.never, L("不自动交还"))],
                         selection: $fans.handBackDelay)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("交还给 macOS")
                    Text("手动转速多久后自动交还").font(.uiCaption2).foregroundStyle(Theme.ink3)
                }
            }
        } header: {
            Text("手动")
        } footer: {
            FooterNote(L("只对手动模式计时：手动转速不看温度，忘了关会一直按这个转速转。曲线模式跟着温度走，一直运行到你切回自动。"))
        }
    }

    // MARK: 保护

    private var safetySection: some View {
        Section("保护") {
            VStack(alignment: .leading, spacing: 6) {
                bullet(L("转速永远不低于每台风扇自己的最低转速，也不高于最高转速。"))
                bullet(L("最热的 CPU / GPU 到 95°C：不管什么模式先把风扇拉满并发通知；降到 85°C 以下 30 秒后恢复。"))
                bullet(L("连续 30 秒读不到温度、写 SMC 出错：交还给 macOS 并发通知。"))
                bullet(L("App 退出、崩溃、10 秒没有心跳、电脑睡眠、服务被停止：服务自己把风扇交还给 macOS。醒来后你选的模式还开着才重新接管。"))
                bullet(L("服务那边还有一道保险：读到 100°C 以上连续几秒，直接交还给 macOS。"))
                bullet(L("命令行 dafeiyu fans 只读状态，MCP 没有改风扇的工具。"))
            }
            .font(.uiCaption)
            .foregroundStyle(Theme.ink2)
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: "·")
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 风扇控制服务：装没装、批没批准、能不能用，和对应的按钮
private struct FanServiceSection: View {
    let fans: FanControlModel

    var body: some View {
        Section {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon.name)
                    .foregroundStyle(icon.color)
                    .font(.uiTitle2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                    Text(explanation).font(.uiCaption).foregroundStyle(Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                    if let e = fans.errorMessage {
                        Text(e).font(.uiCaption).foregroundStyle(Theme.warn)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                buttons
            }
        } header: {
            Text("风扇控制服务")
        } footer: {
            FooterNote(L("改风扇转速要写 SMC（系统管理控制器），这需要管理员权限，所以大肥鱼管家带了一个很小的后台服务专门做这件事。它只接受同一个开发者签名的大肥鱼管家连接，App 退出、断开、睡眠时都会把风扇交还给 macOS。卸载服务后风扇回到系统控制。"))
        }
    }

    private var icon: (name: String, color: Color) {
        switch fans.serviceState {
        case .enabled: return fans.errorMessage == nil ? ("checkmark.shield.fill", Theme.ok) : ("exclamationmark.shield.fill", Theme.warn)
        case .requiresApproval: return ("hand.raised.fill", Theme.warn)
        case .notInstalled: return ("shield", Theme.ink3)
        case .adHocBuild, .missingFromBundle: return ("xmark.shield", Theme.ink3)
        }
    }

    private var title: String {
        switch fans.serviceState {
        case .enabled: return L("已安装，可以使用")
        case .requiresApproval: return L("已安装，等你在系统设置里允许")
        case .notInstalled: return L("还没安装")
        case .adHocBuild: return L("这个版本不能安装")
        case .missingFromBundle: return L("这个构建里没有风扇控制服务")
        }
    }

    private var explanation: String {
        switch fans.serviceState {
        case .enabled:
            return L("服务异常退出后，系统会重新启动它并优先交还风扇。没有连接或待处理任务时，服务空闲 10 分钟后退出。")
        case .requiresApproval:
            return L("打开 系统设置 › 通用 › 登录项与扩展，在“允许在后台”里打开大肥鱼管家。允许后回到这里就能用。")
        case .notInstalled:
            return L("安装时 macOS 会提示“已添加后台项目”，然后需要在 系统设置 › 通用 › 登录项与扩展 里允许一次。")
        case .adHocBuild:
            return L("当前构建使用临时签名，缺少开发者团队 ID，无法安装风扇控制服务。请从 GitHub 下载带开发者签名的完整版，或用自己的开发者证书在本机编译。")
        case .missingFromBundle:
            return L("直接运行的开发版没有把服务打包进 App；用 scripts/build_app.sh 打出来的 App 才有。")
        }
    }

    @ViewBuilder private var buttons: some View {
        switch fans.serviceState {
        case .notInstalled:
            Button("安装") { fans.install() }.disabled(fans.busy)
        case .requiresApproval:
            Button("打开系统设置") { fans.openApproval() }
            Button("卸载") { fans.uninstall() }.disabled(fans.busy)
        case .enabled:
            Button("重新安装") { fans.reinstall() }.disabled(fans.busy)
                .help(L("更新 App 后连不上服务时用：先卸载再重新登记"))
            Button("卸载") { fans.uninstall() }.disabled(fans.busy)
        case .adHocBuild:
            Link(L("下载完整版"), destination: UpdateChecker.releasesPage)
        case .missingFromBundle:
            EmptyView()
        }
    }
}
