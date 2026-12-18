import DafeiyuFanKit
import PomeloCore
import SwiftUI

/// 曲线编辑器：横轴是最热的 CPU / GPU 温度（30–105 °C），纵轴是风扇转速（0% = 最低转速，100% = 最高转速）。
/// 拖动点改位置；点空白处加一个点；点一下某个点可以输入准确的数值或删掉它。
/// 预设曲线只能看（editable 为 false）
struct FanCurveEditor: View {
    let curve: FanCurve
    var editable = true
    /// 现在最热的温度，画一条竖线
    var current: Double?
    var onChange: (FanCurve) -> Void = { _ in }

    @State private var dragging: Int?
    /// 正在输入准确数值的点
    @State private var editing: Int?
    /// 拖动时的曲线（松手才交给 onChange，免得每一帧都存一次）
    @State private var draft: FanCurve?

    private let inset = EdgeInsets(top: 10, leading: 36, bottom: 22, trailing: 12)
    private let lo = FanCurve.minCelsius, hi = FanCurve.maxCelsius

    var body: some View {
        let shown = draft ?? curve
        GeometryReader { geo in
            let plot = CGRect(x: inset.leading, y: inset.top,
                              width: max(1, geo.size.width - inset.leading - inset.trailing),
                              height: max(1, geo.size.height - inset.top - inset.bottom))
            ZStack(alignment: .topLeading) {
                grid(plot)
                area(shown, plot).fill(Theme.fan.opacity(0.12))
                line(shown, plot).stroke(Theme.fan, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                if let t = current, FanSafety.plausible(t) { marker(t, plot) }
                ForEach(Array(shown.points.enumerated()), id: \.offset) { i, p in
                    handle(i, p, plot)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { location in
                guard editable, plot.insetBy(dx: -6, dy: -6).contains(location) else { return }
                if let added = curve.adding(point(at: location, plot)) {
                    onChange(added.curve)
                    editing = added.index
                }
            }
        }
        .frame(minHeight: 180)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("风扇曲线"))
        .accessibilityValue(shown.points.map { "\(Int($0.celsius))°C \(Int($0.percent))%" }.joined(separator: ", "))
    }

    // MARK: 坐标

    private func position(_ p: FanCurvePoint, _ plot: CGRect) -> CGPoint {
        CGPoint(x: plot.minX + (p.celsius - lo) / (hi - lo) * plot.width,
                y: plot.maxY - p.percent / 100 * plot.height)
    }

    private func point(at location: CGPoint, _ plot: CGRect) -> FanCurvePoint {
        FanCurvePoint(lo + (location.x - plot.minX) / plot.width * (hi - lo),
                      (plot.maxY - location.y) / plot.height * 100)
    }

    // MARK: 画

    private func grid(_ plot: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            Path { path in
                for c in stride(from: 30.0, through: 100, by: 10) {
                    let x = plot.minX + (c - lo) / (hi - lo) * plot.width
                    path.move(to: CGPoint(x: x, y: plot.minY))
                    path.addLine(to: CGPoint(x: x, y: plot.maxY))
                }
                for v in stride(from: 0.0, through: 100, by: 25) {
                    let y = plot.maxY - v / 100 * plot.height
                    path.move(to: CGPoint(x: plot.minX, y: y))
                    path.addLine(to: CGPoint(x: plot.maxX, y: y))
                }
            }
            .stroke(Theme.line, lineWidth: 1)
            ForEach(Array(stride(from: 30.0, through: 100, by: 10)), id: \.self) { c in
                Text("\(Int(c))°").font(.geist(9)).foregroundStyle(Theme.ink3).monospacedDigit()
                    .position(x: plot.minX + (c - lo) / (hi - lo) * plot.width, y: plot.maxY + 11)
            }
            ForEach([0.0, 50, 100], id: \.self) { v in
                Text(v == 0 ? L("最低") : v == 100 ? L("最高") : "50%").font(.geist(9)).foregroundStyle(Theme.ink3)
                    .position(x: plot.minX - 18, y: plot.maxY - v / 100 * plot.height)
            }
            // 过热保护线：到这里不管曲线怎么画都会拉满
            let guardX = plot.minX + (FanSafety.overrideCelsius - lo) / (hi - lo) * plot.width
            Path { path in
                path.move(to: CGPoint(x: guardX, y: plot.minY))
                path.addLine(to: CGPoint(x: guardX, y: plot.maxY))
            }
            .stroke(Theme.danger.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            .help(L("\(Int(FanSafety.overrideCelsius))°C 以上不管曲线怎么画都会拉满"))
        }
    }

    private func line(_ c: FanCurve, _ plot: CGRect) -> Path {
        Path { path in
            guard let first = c.points.first, let last = c.points.last else { return }
            // 第一个点左边、最后一个点右边是平的
            path.move(to: CGPoint(x: plot.minX, y: position(first, plot).y))
            for p in c.points { path.addLine(to: position(p, plot)) }
            path.addLine(to: CGPoint(x: plot.maxX, y: position(last, plot).y))
        }
    }

    private func area(_ c: FanCurve, _ plot: CGRect) -> Path {
        var path = line(c, plot)
        path.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
        path.addLine(to: CGPoint(x: plot.minX, y: plot.maxY))
        path.closeSubpath()
        return path
    }

    private func marker(_ t: Double, _ plot: CGRect) -> some View {
        let x = plot.minX + (min(hi, max(lo, t)) - lo) / (hi - lo) * plot.width
        return ZStack(alignment: .topLeading) {
            Path { path in
                path.move(to: CGPoint(x: x, y: plot.minY))
                path.addLine(to: CGPoint(x: x, y: plot.maxY))
            }
            .stroke(Theme.temperature, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            Text("现在 \(Int(t.rounded()))°C").font(.geist(9, .semibold)).foregroundStyle(Theme.temperature)
                .fixedSize()
                .position(x: min(plot.maxX - 30, max(plot.minX + 30, x)), y: plot.minY + 2)
        }
    }

    private func handle(_ i: Int, _ p: FanCurvePoint, _ plot: CGRect) -> some View {
        let at = position(p, plot)
        let active = dragging == i || editing == i
        return Circle()
            .fill(active ? Theme.fan : Theme.page2)
            .overlay(Circle().stroke(Theme.fan, lineWidth: 2))
            .frame(width: editable ? 11 : 8, height: editable ? 11 : 8)
            .padding(6)
            .contentShape(Circle())
            .position(at)
            .gesture(editable ? drag(i, plot) : nil)
            .popover(isPresented: Binding(get: { editing == i }, set: { if !$0 { editing = nil } }), arrowEdge: .top) {
                FanCurvePointForm(curve: curve, index: i) { onChange($0) } remove: {
                    editing = nil
                    onChange(curve.removing(i))
                }
            }
            .help(editable ? L("\(Int(p.celsius))°C → \(Int(p.percent))%（拖动改位置，点一下输入准确数值）") : "\(Int(p.celsius))°C → \(Int(p.percent))%")
    }

    /// 拖动挪点；几乎没动就算点了一下，弹出输入框
    private func drag(_ i: Int, _ plot: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { v in
                guard abs(v.translation.width) + abs(v.translation.height) > 2 else { return }
                dragging = i
                draft = curve.moving(i, to: point(at: v.location, plot))
            }
            .onEnded { v in
                defer { dragging = nil; draft = nil }
                if let d = draft, dragging == i {
                    onChange(d)
                } else if abs(v.translation.width) + abs(v.translation.height) <= 2 {
                    editing = i
                }
            }
    }
}

/// 点一下曲线上的点弹出的小表单：准确的温度和转速，删除
private struct FanCurvePointForm: View {
    let curve: FanCurve
    let index: Int
    let change: (FanCurve) -> Void
    let remove: () -> Void

    var body: some View {
        if curve.points.indices.contains(index) {
            let p = curve.points[index]
            VStack(alignment: .leading, spacing: 10) {
                Text("第 \(index + 1) 个点").font(.uiCallout.weight(.semibold))
                Stepper(value: Binding(get: { p.celsius }, set: { change(curve.moving(index, to: FanCurvePoint($0, p.percent))) }),
                        in: FanCurve.minCelsius...FanCurve.maxCelsius, step: 1) {
                    HStack {
                        Text("温度").foregroundStyle(Theme.ink3).frame(width: 36, alignment: .leading)
                        TextField("", value: Binding(get: { p.celsius }, set: { change(curve.moving(index, to: FanCurvePoint($0, p.percent))) }),
                                  format: .number.precision(.fractionLength(0)))
                            .frame(width: 48).multilineTextAlignment(.trailing)
                        Text(verbatim: "°C")
                    }
                }
                Stepper(value: Binding(get: { p.percent }, set: { change(curve.moving(index, to: FanCurvePoint(p.celsius, $0))) }),
                        in: 0...100, step: 5) {
                    HStack {
                        Text("转速").foregroundStyle(Theme.ink3).frame(width: 36, alignment: .leading)
                        TextField("", value: Binding(get: { p.percent }, set: { change(curve.moving(index, to: FanCurvePoint(p.celsius, $0))) }),
                                  format: .number.precision(.fractionLength(0)))
                            .frame(width: 48).multilineTextAlignment(.trailing)
                        Text(verbatim: "%")
                    }
                }
                Text("0% 是这台风扇的最低转速，100% 是最高转速").font(.uiCaption2).foregroundStyle(Theme.ink3)
                HStack {
                    Spacer()
                    Button(role: .destructive, action: remove) { Text("删掉这个点") }
                        .disabled(curve.points.count <= 2)
                }
            }
            .font(.uiCaption)
            .padding(14)
            .frame(width: 240)
        }
    }
}
