import DafeiyuFanKit
import PomeloCore
import SwiftUI

/// 手动模式：每台风扇一根滑杆，加上“一起调”开关。拖的时候只改界面上的数，松手才写进服务
struct FanManualSliders: View {
    @Bindable var fans: FanControlModel
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            ForEach(fans.fans) { f in
                FanManualSlider(fans: fans, fan: f, compact: compact)
            }
            if fans.fans.count > 1 {
                Toggle(isOn: $fans.manualLinked) {
                    Text("所有风扇一起调").font(compact ? .uiCaption2 : .uiCaption)
                }
                .toggleStyle(.checkbox)
            }
        }
    }
}

/// 一台风扇的滑杆：0% = 这台风扇的最低转速，100% = 最高转速（不会低于最低转速）
struct FanManualSlider: View {
    let fans: FanControlModel
    let fan: FanReading
    var compact = false

    var body: some View {
        let percent = fans.manualPercent(fan.index)
        let rpm = FanMath.clampTarget(FanMath.rpm(percent: percent, limits: fan.limits), limits: fan.limits)
        HStack(spacing: 8) {
            Text("风扇 \(fan.index + 1)").foregroundStyle(Theme.ink3)
                .frame(width: compact ? 40 : 48, alignment: .leading)
            Slider(value: Binding(get: { percent }, set: { fans.setManualPercent($0, fan: fan.index, commit: false) }),
                   in: 0...100) { editing in
                if !editing { fans.setManualPercent(fans.manualPercent(fan.index), fan: fan.index, commit: true) }
            }
            .controlSize(compact ? .mini : .small)
            .tint(Theme.fan)
            Text(rpm.map { "\($0) RPM" } ?? "—").monospacedDigit()
                .frame(width: compact ? 70 : 78, alignment: .trailing)
        }
        .font(compact ? .uiCaption2 : .uiCaption)
        .help(L("最低 \(Int(fan.min)) RPM，最高 \(Int(fan.max)) RPM"))
    }
}
