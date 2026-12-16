import AppKit
import SwiftUI

// 三个桌面小组件的视图（小组件扩展和 App 的预览共用，不依赖 WidgetKit）：
//   · AI 余量：订阅额度最紧张的窗口（环形）+ 其他窗口的进度条
//   · 今日 Token：今天用了多少 token（Claude / Codex），最近 7 天柱状图
//   · 电脑状态：磁盘、内存、可清理，配大肥鱼干饭图
// 配色用大肥鱼的颜色（DafeiyuPalette）：浅色是米白底 + 藏青字，深色是深海夜色。

public enum WidgetSize: Sendable {
    case small, medium

    /// macOS 桌面小组件的大致尺寸（预览用）
    public var previewSize: CGSize { self == .small ? CGSize(width: 170, height: 170) : CGSize(width: 364, height: 170) }
}

/// 小组件的颜色
public struct WidgetTheme {
    public let scheme: ColorScheme
    public init(_ scheme: ColorScheme) { self.scheme = scheme }
    var dark: Bool { scheme == .dark }

    public var backgroundTop: Color { Color(dfyHex: dark ? 0x0F2440 : 0xFFFFFF) }
    public var backgroundBottom: Color { Color(dfyHex: dark ? 0x06101C : 0xE4EFFA) }
    var ink: Color { Color(DafeiyuPalette.ink, scheme) }
    var ink2: Color { Color(DafeiyuPalette.ink2, scheme) }
    var ink3: Color { Color(DafeiyuPalette.ink3, scheme) }
    var accent: Color { Color(DafeiyuPalette.whale, scheme) }
    var mist: Color { Color(DafeiyuPalette.mistBlue, scheme) }
    var peach: Color { Color(DafeiyuPalette.peachy, scheme) }
    var warn: Color { Color(dfyHex: dark ? 0xFBBF24 : 0xD97706) }
    var danger: Color { Color(dfyHex: dark ? 0xF87171 : 0xDC2626) }
    var ok: Color { Color(dfyHex: dark ? 0x4ADE80 : 0x16A34A) }
    var track: Color { ink.opacity(dark ? 0.14 : 0.10) }
    /// Claude 用珊瑚色，Codex 用海蓝，Antigravity 用青绿（和 App 里“AI 用量”的三个颜色一样）
    var claude: Color { peach }
    var codex: Color { accent }
    var antigravity: Color { Color(dfyHex: dark ? 0x2DD4BF : 0x0D9488) }

    /// 额度的颜色：80% 以上警示，用完是红色
    func usage(_ usedPercent: Double) -> Color {
        usedPercent >= 99.95 ? danger : usedPercent >= 80 ? warn : accent
    }
}

/// 小组件背景：海雾白 / 深海的渐变，左上角一团海蓝的光，右下角一团海雾
public struct WidgetBackground: View {
    @Environment(\.colorScheme) private var scheme
    public init() {}
    public var body: some View {
        let t = WidgetTheme(scheme)
        ZStack {
            LinearGradient(colors: [t.backgroundTop, t.backgroundBottom], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [t.accent.opacity(scheme == .dark ? 0.28 : 0.16), .clear], center: .topLeading, startRadius: 0, endRadius: 190)
            RadialGradient(colors: [t.mist.opacity(scheme == .dark ? 0.14 : 0.20), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 160)
        }
    }
}

/// 大肥鱼头像 / 干饭图（扩展和 App 的 Resources 里都有 dafeiyu-avatar.png、dafeiyu-meal.png）
public enum DafeiyuArt {
    public static func image(_ name: String) -> NSImage? {
        if let img = Bundle.main.image(forResource: name) { return img }
        #if DEBUG
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return NSImage(contentsOf: repo.appendingPathComponent("Resources/Widgets/\(name).png"))
        #else
        return nil
        #endif
    }
}

struct Avatar: View {
    var size: CGFloat
    var body: some View {
        if let img = DafeiyuArt.image("dafeiyu-avatar") {
            Image(nsImage: img).resizable().interpolation(.high).scaledToFill()
                .frame(width: size, height: size).clipShape(Circle())
        } else {
            Circle().fill(Color(dfyHex: DafeiyuPalette.hair)).frame(width: size, height: size)
        }
    }
}

/// 标题行：头像 + 标题 + 右侧小字
struct WidgetHeader: View {
    let title: String
    var trailing: String?
    let theme: WidgetTheme
    var body: some View {
        HStack(spacing: 5) {
            Avatar(size: 16)
            Text(verbatim: title).font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.ink2).lineLimit(1)
            Spacer(minLength: 2)
            if let trailing {
                Text(verbatim: trailing).font(.system(size: 9.5, weight: .medium)).foregroundStyle(theme.ink3).lineLimit(1)
            }
        }
    }
}

/// 环形进度
struct Ring: View {
    var fraction: Double
    var color: Color
    var track: Color
    var width: CGFloat = 8
    var body: some View {
        ZStack {
            Circle().stroke(track, lineWidth: width)
            Circle().trim(from: 0, to: max(0.001, min(1, fraction)))
                .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

/// 细进度条
struct Bar: View {
    var fraction: Double
    var color: Color
    var track: Color
    var height: CGFloat = 5
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule().fill(color).frame(width: max(height, g.size.width * max(0, min(1, fraction))))
            }
        }
        .frame(height: height)
    }
}

/// “3 天 4 小时后重置”（自动刷新的相对时间）
struct ResetText: View {
    let date: Date?
    let lang: WidgetLanguage
    var body: some View {
        if let date, date > Date() {
            if lang == .en {
                Text(verbatim: "Resets in ") + Text(date, style: .relative)
            } else {
                Text(date, style: .relative) + Text(verbatim: WL("后重置", lang))
            }
        } else if date != nil {
            Text(verbatim: WL("即将重置", lang))
        } else {
            Text(verbatim: "")
        }
    }
}

// MARK: - AI 余量

public struct AIQuotaWidgetView: View {
    let snapshot: WidgetSnapshot?
    let size: WidgetSize
    @Environment(\.colorScheme) private var scheme

    public init(snapshot: WidgetSnapshot?, size: WidgetSize) {
        self.snapshot = snapshot
        self.size = size
    }

    var lang: WidgetLanguage { WidgetLanguage(snapshot: snapshot?.lang) }

    /// 所有账号的窗口，最紧张的在前
    var rows: [(account: WidgetSnapshot.Account, window: WidgetSnapshot.Window)] {
        let all = (snapshot?.ai?.accounts ?? []).flatMap { a in a.windows.map { (a, $0) } }
        return all.sorted { $0.1.usedPercent > $1.1.usedPercent }
    }

    public var body: some View {
        let t = WidgetTheme(scheme)
        VStack(alignment: .leading, spacing: 0) {
            WidgetHeader(title: WL("AI 余量", lang), trailing: size == .medium ? tokensLine : nil, theme: t)
            Spacer(minLength: 6)
            if let top = rows.first {
                if size == .small {
                    small(top.account, top.window, t)
                } else {
                    HStack(alignment: .center, spacing: 14) {
                        ringBlock(top.account, top.window, t, diameter: 92)
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(rows.prefix(3).enumerated()), id: \.offset) { _, r in
                                windowRow(r.account, r.window, t)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            } else {
                empty(t)
            }
        }
        .environment(\.locale, lang.locale)
    }

    var tokensLine: String? {
        guard let n = snapshot?.ai?.tokensToday else { return nil }
        return WL("今日 \(WidgetFormat.tokens(n, lang)) token", lang)
    }

    func title(_ a: WidgetSnapshot.Account, _ w: WidgetSnapshot.Window) -> String {
        "\(a.name) · \(WidgetFormat.window(w.minutes, lang))" + (w.model.map { " · \($0)" } ?? "")
    }

    func small(_ a: WidgetSnapshot.Account, _ w: WidgetSnapshot.Window, _ t: WidgetTheme) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                ringBlock(a, w, t, diameter: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: a.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(t.ink).lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(verbatim: WidgetFormat.window(w.minutes, lang) + (w.model.map { " · \($0)" } ?? ""))
                        .font(.system(size: 10.5)).foregroundStyle(t.ink3).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            ResetText(date: w.resetsAt, lang: lang).font(.system(size: 10.5, weight: .medium)).foregroundStyle(t.ink2).lineLimit(1)
            if rows.count > 1 {
                Text(verbatim: WL("另有 \(rows.count - 1) 个额度窗口", lang)).font(.system(size: 9.5)).foregroundStyle(t.ink3).lineLimit(1)
            }
        }
    }

    func ringBlock(_ a: WidgetSnapshot.Account, _ w: WidgetSnapshot.Window, _ t: WidgetTheme, diameter: CGFloat) -> some View {
        ZStack {
            Ring(fraction: w.remainingPercent / 100, color: t.usage(w.usedPercent), track: t.track, width: diameter > 80 ? 9 : 7)
            VStack(spacing: 0) {
                Text(verbatim: "\(Int(w.remainingPercent.rounded()))%")
                    .font(.system(size: diameter > 80 ? 22 : 16, weight: .bold, design: .rounded)).foregroundStyle(t.ink)
                Text(verbatim: WL("剩余", lang)).font(.system(size: 9)).foregroundStyle(t.ink3)
            }
        }
        .frame(width: diameter, height: diameter)
    }

    func windowRow(_ a: WidgetSnapshot.Account, _ w: WidgetSnapshot.Window, _ t: WidgetTheme) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(verbatim: title(a, w)).font(.system(size: 10.5, weight: .medium)).foregroundStyle(t.ink2).lineLimit(1)
                Spacer(minLength: 2)
                Text(verbatim: WL("剩 \(Int(w.remainingPercent.rounded()))%", lang)).font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(t.usage(w.usedPercent))
            }
            Bar(fraction: w.usedPercent / 100, color: t.usage(w.usedPercent), track: t.track, height: 4)
            ResetText(date: w.resetsAt, lang: lang).font(.system(size: 9)).foregroundStyle(t.ink3).lineLimit(1)
        }
    }

    func empty(_ t: WidgetTheme) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: WL("还没有额度数据", lang)).font(.system(size: 13, weight: .semibold)).foregroundStyle(t.ink)
            Text(verbatim: WL("用过 Codex，或在大肥鱼管家的“AI 用量”里接入 Claude Code 后显示", lang))
                .font(.system(size: 10.5)).foregroundStyle(t.ink3).lineLimit(3)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 今日 Token

public struct TokensWidgetView: View {
    let snapshot: WidgetSnapshot?
    let size: WidgetSize
    @Environment(\.colorScheme) private var scheme

    public init(snapshot: WidgetSnapshot?, size: WidgetSize) {
        self.snapshot = snapshot
        self.size = size
    }

    var lang: WidgetLanguage { WidgetLanguage(snapshot: snapshot?.lang) }

    public var body: some View {
        let t = WidgetTheme(scheme)
        let ai = snapshot?.ai
        VStack(alignment: .leading, spacing: 0) {
            WidgetHeader(title: WL("今日 Token", lang), trailing: ai?.tokensAt.map { time($0) }, theme: t)
            Spacer(minLength: 4)
            if let today = ai?.tokensToday {
                if size == .small {
                    // 三个工具都有时多一行：数字、间距、柱子各收一点，小号里还放得下
                    let tight = toolRows(ai, t).count > 2
                    VStack(alignment: .leading, spacing: tight ? 4 : 5) {
                        big(today, t, tight: tight)
                        split(ai, t, tight: tight)
                        Spacer(minLength: 0)
                        bars(ai?.last7Days ?? [], t, labels: false).frame(height: tight ? 18 : 26)
                    }
                } else {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 6) {
                            big(today, t)
                            split(ai, t)
                            Spacer(minLength: 0)
                            if let week = ai?.tokensWeek {
                                Text(verbatim: WL("近 7 天 \(WidgetFormat.tokens(week, lang))", lang))
                                    .font(.system(size: 10.5, weight: .medium)).foregroundStyle(t.ink3)
                            }
                        }
                        .frame(width: 140, alignment: .leading)
                        bars(ai?.last7Days ?? [], t, labels: true)
                    }
                }
            } else {
                Text(verbatim: WL("还没有统计", lang)).font(.system(size: 13, weight: .semibold)).foregroundStyle(t.ink)
                Text(verbatim: WL("打开大肥鱼管家的“AI 用量”，读取 Claude Code、Codex、Antigravity 的本地记录后显示", lang))
                    .font(.system(size: 10.5)).foregroundStyle(t.ink3).lineLimit(3).padding(.top, 4)
                Spacer(minLength: 0)
            }
        }
        .environment(\.locale, lang.locale)
    }

    func time(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }

    func big(_ n: Int64, _ t: WidgetTheme, tight: Bool = false) -> some View {
        Text(verbatim: WidgetFormat.tokens(n, lang))
            .font(.system(size: size == .small ? (tight ? 24 : 26) : 30, weight: .bold, design: .rounded))
            .foregroundStyle(t.ink).lineLimit(1).minimumScaleFactor(0.6)
    }

    /// 今天各个工具用了多少（顺序固定：Claude、Codex、Antigravity；没有数据的不列）
    func toolRows(_ ai: WidgetSnapshot.AIInfo?, _ t: WidgetTheme) -> [(name: String, tokens: Int64, color: Color)] {
        var rows: [(name: String, tokens: Int64, color: Color)] = []
        if let c = ai?.tokensTodayClaude { rows.append(("Claude", c, t.claude)) }
        if let c = ai?.tokensTodayCodex { rows.append(("Codex", c, t.codex)) }
        if let c = ai?.tokensTodayAntigravity { rows.append(("Antigravity", c, t.antigravity)) }
        return rows
    }

    func split(_ ai: WidgetSnapshot.AIInfo?, _ t: WidgetTheme, tight: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: tight ? 1 : 2) {
            ForEach(toolRows(ai, t), id: \.name) { row in
                dot(row.name, row.tokens, row.color, t)
            }
        }
    }

    func dot(_ name: String, _ n: Int64, _ color: Color, _ t: WidgetTheme) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(verbatim: name).font(.system(size: 10.5)).foregroundStyle(t.ink3)
            Spacer(minLength: 2)
            Text(verbatim: WidgetFormat.tokens(n, lang)).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(t.ink2)
        }
    }

    /// 最近 7 天，今天高亮
    func bars(_ days: [Int64], _ t: WidgetTheme, labels: Bool) -> some View {
        let maxV = max(1, days.max() ?? 1)
        let cal = Calendar.current
        let today = cal.startOfDay(for: snapshot?.ai?.tokensAt ?? Date())
        return HStack(alignment: .bottom, spacing: labels ? 7 : 4) {
            ForEach(Array(days.enumerated()), id: \.offset) { i, v in
                VStack(spacing: 3) {
                    GeometryReader { g in
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(i == days.count - 1 ? t.accent : t.accent.opacity(0.38))
                                .frame(height: max(2, g.size.height * CGFloat(Double(v) / Double(maxV))))
                        }
                    }
                    if labels {
                        let d = cal.date(byAdding: .day, value: i - (days.count - 1), to: today) ?? today
                        Text(verbatim: weekday(d)).font(.system(size: 8.5)).foregroundStyle(t.ink3)
                    }
                }
            }
        }
    }

    func weekday(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = lang.locale
        f.dateFormat = "EEEEE"
        return f.string(from: d)
    }
}

// MARK: - 电脑状态

/// 开发：正在监听的端口、有未提交改动的项目
public struct DevWidgetView: View {
    let snapshot: WidgetSnapshot?
    let size: WidgetSize
    @Environment(\.colorScheme) private var scheme

    public init(snapshot: WidgetSnapshot?, size: WidgetSize) {
        self.snapshot = snapshot
        self.size = size
    }

    var lang: WidgetLanguage { WidgetLanguage(snapshot: snapshot?.lang) }

    public var body: some View {
        let t = WidgetTheme(scheme)
        VStack(alignment: .leading, spacing: 0) {
            WidgetHeader(title: WL("开发", lang), trailing: snapshot?.dev.map { WidgetFormat.clock($0.updatedAt) }, theme: t)
            Spacer(minLength: 6)
            if let d = snapshot?.dev {
                if size == .small {
                    small(d, t)
                } else {
                    HStack(alignment: .top, spacing: 14) {
                        Link(destination: URL(string: "dafeiyu://services")!) { portsColumn(d, t) }
                        Link(destination: URL(string: "dafeiyu://repos")!) { reposColumn(d, t) }
                    }
                }
            } else {
                Text(verbatim: WL("打开大肥鱼管家后显示正在监听的端口和没提交的项目", lang))
                    .font(.system(size: 11)).foregroundStyle(t.ink3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .environment(\.locale, lang.locale)
    }

    func small(_ d: WidgetSnapshot.DevInfo, _ t: WidgetTheme) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            count(d.portCount, WL("个端口在监听", lang), t.accent, t)
            count(d.dirtyCount, WL("个项目没提交", lang), d.dirtyCount > 0 ? t.peach : t.ok, t)
            if let p = d.ports.first {
                Text(verbatim: ":\(p.port) \(p.project ?? p.process)").font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(t.ink3).lineLimit(1)
            }
        }
    }

    func count(_ n: Int, _ label: String, _ color: Color, _ t: WidgetTheme) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(verbatim: "\(n)").font(.system(size: 24, weight: .bold, design: .rounded)).foregroundStyle(color)
            Text(verbatim: label).font(.system(size: 10.5, weight: .medium)).foregroundStyle(t.ink2).lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    func portsColumn(_ d: WidgetSnapshot.DevInfo, _ t: WidgetTheme) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            columnTitle(WL("端口 \(d.portCount)", lang), t)
            if d.ports.isEmpty {
                Text(verbatim: WL("没有在监听的端口", lang)).font(.system(size: 10.5)).foregroundStyle(t.ink3)
            }
            ForEach(d.ports.prefix(4)) { p in
                HStack(spacing: 5) {
                    Text(verbatim: "\(p.port)").font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(t.accent)
                        .frame(width: 38, alignment: .leading)
                    Text(verbatim: p.project ?? p.process).font(.system(size: 10.5)).foregroundStyle(t.ink2).lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func reposColumn(_ d: WidgetSnapshot.DevInfo, _ t: WidgetTheme) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            columnTitle(WL("没提交 \(d.dirtyCount)", lang), t)
            if d.dirtyRepos.isEmpty {
                Text(verbatim: WL("\(d.repoCount) 个项目都提交了", lang)).font(.system(size: 10.5)).foregroundStyle(t.ok)
            }
            ForEach(d.dirtyRepos.prefix(4)) { r in
                HStack(spacing: 5) {
                    Text(verbatim: r.name).font(.system(size: 10.5)).foregroundStyle(t.ink2).lineLimit(1)
                    Spacer(minLength: 2)
                    Text(verbatim: "\(r.changed)").font(.system(size: 10.5, weight: .semibold, design: .monospaced)).foregroundStyle(t.peach)
                    if r.ahead > 0 {
                        Text(verbatim: "↑\(r.ahead)").font(.system(size: 9.5, weight: .medium, design: .monospaced)).foregroundStyle(t.ink3)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func columnTitle(_ s: String, _ t: WidgetTheme) -> some View {
        Text(verbatim: s).font(.system(size: 10, weight: .semibold)).foregroundStyle(t.ink3).textCase(.uppercase)
    }
}

public struct SystemWidgetView: View {
    let snapshot: WidgetSnapshot?
    let live: WidgetSnapshot.SystemInfo?
    let size: WidgetSize
    @Environment(\.colorScheme) private var scheme

    /// live：小组件自己算的磁盘 / 内存（快照旧了也准）
    public init(snapshot: WidgetSnapshot?, live: WidgetSnapshot.SystemInfo?, size: WidgetSize) {
        self.snapshot = snapshot
        self.live = live
        self.size = size
    }

    var lang: WidgetLanguage { WidgetLanguage(snapshot: snapshot?.lang) }

    public var body: some View {
        let t = WidgetTheme(scheme)
        let s = live ?? snapshot?.system
        let fromApp = snapshot?.system
        VStack(alignment: .leading, spacing: 0) {
            WidgetHeader(title: s?.volumeName ?? WL("电脑状态", lang), trailing: nil, theme: t)
            Spacer(minLength: 6)
            if let s {
                HStack(alignment: .center, spacing: size == .small ? 10 : 12) {
                    disk(s, t, diameter: size == .small ? 62 : 78)
                    VStack(alignment: .leading, spacing: 7) {
                        memory(s, t)
                        if size == .medium, let cpu = fromApp?.cpu {
                            meter(WL("CPU", lang), cpu, t.accent, t)
                        }
                        if size == .medium, let c = fromApp?.cleanable, c > 0 {
                            Text(verbatim: WL("可清理 \(WidgetFormat.bytes(c))", lang)).font(.system(size: 10, weight: .medium))
                                .foregroundStyle(t.peach).lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if size == .medium, let meal = DafeiyuArt.image("dafeiyu-meal") {
                        Image(nsImage: meal).resizable().interpolation(.high).scaledToFill()
                            .frame(width: 96, height: 96)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(t.ink.opacity(0.08), lineWidth: 1))
                    }
                }
                Spacer(minLength: 4)
                if size == .small, let c = fromApp?.cleanable, c > 0 {
                    Text(verbatim: WL("可清理 \(WidgetFormat.bytes(c))", lang)).font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(t.peach).lineLimit(1).minimumScaleFactor(0.8)
                } else if size == .small, let total = fromApp?.cleanedTotal, total > 0 {
                    Text(verbatim: WL("已清理 \(WidgetFormat.bytes(total))", lang)).font(.system(size: 10)).foregroundStyle(t.ink3).lineLimit(1)
                }
                if size == .medium, let total = fromApp?.cleanedTotal, total > 0 {
                    Text(verbatim: WL("大肥鱼已帮你清理 \(WidgetFormat.bytes(total))", lang)).font(.system(size: 10)).foregroundStyle(t.ink3)
                        .lineLimit(1)
                }
            } else {
                Text(verbatim: WL("读不到磁盘信息", lang)).font(.system(size: 12)).foregroundStyle(t.ink3)
                Spacer(minLength: 0)
            }
        }
        .environment(\.locale, lang.locale)
    }

    func disk(_ s: WidgetSnapshot.SystemInfo, _ t: WidgetTheme, diameter: CGFloat) -> some View {
        let used = s.diskTotal > 0 ? 1 - Double(s.diskFree) / Double(s.diskTotal) : 0
        let low = s.diskFree < 20_000_000_000 || used > 0.9
        return ZStack {
            Ring(fraction: used, color: low ? t.danger : t.accent, track: t.track, width: diameter > 70 ? 8 : 7)
            VStack(spacing: 0) {
                Text(verbatim: WidgetFormat.bytes(s.diskFree)).font(.system(size: diameter > 70 ? 13 : 11.5, weight: .bold, design: .rounded))
                    .foregroundStyle(t.ink).lineLimit(1).minimumScaleFactor(0.7)
                Text(verbatim: WL("可用", lang)).font(.system(size: 9)).foregroundStyle(t.ink3)
            }
            .padding(.horizontal, 8)
        }
        .frame(width: diameter, height: diameter)
    }

    func memory(_ s: WidgetSnapshot.SystemInfo, _ t: WidgetTheme) -> some View {
        let f = s.memoryTotal > 0 ? Double(s.memoryUsed) / Double(s.memoryTotal) : 0
        return meter(WL("内存", lang), f, f > 0.85 ? t.warn : t.mist, t)
    }

    func meter(_ title: String, _ f: Double, _ color: Color, _ t: WidgetTheme) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(verbatim: title).font(.system(size: 10.5, weight: .medium)).foregroundStyle(t.ink2)
                    .fixedSize()   // 不换行、不缩小（小尺寸里也放得下“Memory 63%”）
                Spacer(minLength: 2)
                Text(verbatim: "\(Int((f * 100).rounded()))%").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(t.ink2)
                    .fixedSize()
            }
            Bar(fraction: f, color: color, track: t.track, height: 4)
        }
    }
}

// MARK: - 小组件自己读的系统信息

public enum WidgetSystemProbe {
    /// 启动磁盘和内存（扩展里允许的 API：卷信息、host_statistics64）
    public static func read() -> WidgetSnapshot.SystemInfo? {
        let url = URL(fileURLWithPath: "/")
        // 和 App 一样：可用 = 真正空闲的空间（不含 APFS 可清除空间）
        guard let v = try? url.resourceValues(forKeys: [.volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let total = v.volumeTotalCapacity, total > 0 else { return nil }
        let free = Int64(v.volumeAvailableCapacity ?? 0)
        let (used, memTotal) = memory()
        return WidgetSnapshot.SystemInfo(volumeName: v.volumeLocalizedName ?? "Macintosh HD", diskFree: free, diskTotal: Int64(total),
                                         memoryUsed: used, memoryTotal: memTotal)
    }

    /// 已用内存 = App 内存 + 联动 + 压缩（和 App 的系统监控、“活动监视器”的“已使用内存”一致）
    static func memory() -> (Int64, Int64) {
        let total = Int64(ProcessInfo.processInfo.physicalMemory)
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard r == KERN_SUCCESS else { return (0, total) }
        let page = Int64(pageSize)
        let app = max(0, Int64(stats.internal_page_count) - Int64(stats.purgeable_count)) * page
        let used = app + Int64(stats.wire_count) * page + Int64(stats.compressor_page_count) * page
        return (min(total, used), total)
    }
}

// MARK: - 预览（App 的调试渲染用）

/// 一个小组件在桌面上的样子：圆角 + 背景
public struct WidgetFrame<Content: View>: View {
    let size: WidgetSize
    let content: Content
    public init(_ size: WidgetSize, @ViewBuilder content: () -> Content) {
        self.size = size
        self.content = content()
    }

    public var body: some View {
        content
            .padding(14)
            .frame(width: size.previewSize.width, height: size.previewSize.height)
            .background(WidgetBackground())
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
    }
}
