import Charts
import PomeloCore
import SwiftUI

/// “AI 用量”页：订阅余量 + token 消耗
struct AIUsageView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model.aiUsage
        VStack(spacing: 0) {
            ModuleHeader(section: .aiUsage) {
                HStack(spacing: 10) {
                    if let at = m.tokens?.generatedAt, !m.scanning {
                        Text(L("更新于 \(AIQuota.ageText(at))")).font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                    Button { m.refresh(force: true) } label: {
                        Label(m.scanning ? L("读取中…") : L("刷新"), systemImage: "arrow.clockwise")
                    }
                    .disabled(m.scanning)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 智能体会话：打开过钩子（或者有会话）才放在最上面；还没打开时在页面底部放一张说明卡片
                    let agents = model.agentSessions
                    let agentsOn = agents.hooks.values.contains(where: \.installed) || !agents.sessions.isEmpty
                    if agentsOn { AgentSessionsSection() }
                    QuotaSection()
                    TokenSection()
                    if !agentsOn && agents.hooks.values.contains(where: \.present) { AgentHooksSetupCard() }
                    FooterNote(L("只读本机文件：Codex 的会话记录、Claude Code 状态栏存下的额度、Persona 汇总的额度（装了 Persona 时），以及 Claude Code、Codex、Antigravity 会话记录里的用量数字（Antigravity 还从它的会话索引里查每个会话的工作目录）。不读、也不发送任何登录凭据，不保存对话内容。额度的算法参考 Persona：同一账号按“窗口长度 + 重置时间”合并，节奏按时间均匀消耗来比。"))
                    FooterNote(L("费用按 Anthropic、OpenAI 官网的 API 标准价折算（价格表 \(AIPricing.updated)），订阅用户实际不按这个付费；缓存写入按 5 分钟缓存价。要补充或修改价格，编辑 \(Paths.display(AIPricing.overridesPath))。项目按会话启动时的工作目录统计。"))
                }
                .padding(24)
            }
            // “已复制…”这类提示钉在滚动区域上方：复制按钮在页面下半截，提示放在最上面的话看不到
            .pinnedNotice(m.notice) { m.notice = nil }
        }
        // 窗口关到后台、被挡住时也算“没在看”：回到 5 分钟刷新一次
        .whileOnScreen { visible in
            if visible { m.appear() } else { m.disappear() }
            // 智能体的钩子装没装：第一次打开这一页时读一次（设置里改了会自己重读）
            if visible && !model.agentSessions.hooksLoaded { model.agentSessions.refreshHooks() }
        }
    }
}

// MARK: - 订阅余量

private struct QuotaSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.aiUsage
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: L("订阅余量"), detail: L("5 小时、每周额度还剩多少，什么时候重置"))
            if m.accounts.isEmpty {
                HStack(spacing: 12) {
                    SymbolTile(symbol: "gauge.with.dots.needle.0percent", size: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("还没有读到订阅额度").font(.geist(13, .semibold))
                        Text("Codex 用过一次就会有（会话记录里自带额度）；Claude Code 的额度要把状态栏接到大肥鱼管家，见下方。用 API Key 或第三方网关时没有订阅额度。")
                            .font(.uiCaption).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .studioCard()
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 330), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                    ForEach(m.accounts) { AccountCard(account: $0) }
                }
            }
            if !m.accounts.contains(where: { $0.provider == "claude" }) && m.claudeStatusLine != .notInstalled {
                ClaudeSetupCard()
            }
        }
    }
}

private struct SectionTitle: View {
    let title: String
    let detail: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.geist(15, .semibold))
            Text(detail).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
            Spacer()
        }
    }
}

private struct AccountCard: View {
    let account: AIQuotaAccount

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ProviderBadge(provider: account.provider)
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.name).font(.geist(14.5, .semibold)).lineLimit(1)
                    Text(subtitle).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(AIQuota.ageText(account.sampledAt)).font(.uiCaption).foregroundStyle(Theme.ink3)
                    .help(L("这组数字写下的时间。Codex 只在用的时候更新，没在用时数字停在最后一次。"))
            }
            ForEach(account.windows, id: \.self) { WindowRow(window: $0) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard()
    }

    var subtitle: String {
        var parts: [String] = []
        if let plan = account.plan, !account.name.lowercased().contains(plan.lowercased()) { parts.append(plan) }
        parts += account.sources.map {
            switch $0 {
            case .codexLog: return L("Codex 会话记录")
            case .claudeStatusLine: return L("Claude Code 状态栏")
            case .persona: return L("Persona")
            case .agyUsage: return "agy usage"
            }
        }
        return parts.joined(separator: " · ")
    }
}

/// 服务的小圆标
private struct ProviderBadge: View {
    let provider: String
    var body: some View {
        let color: Color = switch provider {
        case "claude": Theme.peach
        case "codex": Theme.whale
        case "agy": Theme.mist
        default: Theme.accent
        }
        Text(String(AIQuota.providerName(provider).prefix(1)))
            .font(.geist(14, .bold))
            .foregroundStyle(color)
            .frame(width: 32, height: 32)
            .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(color.opacity(0.35), lineWidth: 1))
    }
}

private struct WindowRow: View {
    let window: AIQuotaWindow

    var body: some View {
        let w = window
        let now = Date()
        let pace = AIQuota.pace(w, now: now)
        let color = Self.color(w.usedPercent)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(AIQuota.windowTitle(w.minutes) + (w.model.map { " · \($0)" } ?? ""))
                    .font(.geist(12.5, .medium)).foregroundStyle(Theme.ink2).lineLimit(1)
                Spacer()
                Text(L("已用 \(Int(w.usedPercent.rounded()))%")).font(.uiCaption).foregroundStyle(Theme.ink3)
                Text(L("剩 \(Int(w.remainingPercent.rounded()))%")).font(.geistMono(15, .semibold)).foregroundStyle(color)
            }
            QuotaBar(used: w.usedPercent, expected: pace?.expected, color: color)
            if w.resetsAt != nil || pace != nil {
                HStack(spacing: 8) {
                    Text(AIQuota.resetText(w.resetsAt, now: now))
                    Spacer()
                    if let pace {
                        Text(Self.paceText(pace.state)).foregroundStyle(pace.state == .ahead ? Theme.warn : Theme.ink3)
                            .help(L("按时间均匀用的话，现在应该用到 \(Int(pace.expected.rounded()))%"))
                    }
                }
                .font(.uiCaption).foregroundStyle(Theme.ink3)
            }
            if let at = AIQuota.projectedExhaustion(w, now: now) {
                Label(L("照现在的速度，约 \(AIQuota.durationText(at.timeIntervalSince(now)))后用完（重置之前）"),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.uiCaption).foregroundStyle(Theme.warn)
            }
        }
    }

    static func color(_ used: Double) -> Color {
        used >= 99.95 ? Theme.danger : used >= AIQuota.warnPercent ? Theme.warn : Theme.accent
    }

    static func paceText(_ s: AIQuota.PaceState) -> String {
        switch s {
        case .ahead: return L("用得偏快")
        case .behind: return L("用得偏慢")
        case .onTrack: return L("节奏正常")
        }
    }
}

/// 额度条：已用部分 + 按时间均匀消耗时“应该用到”的刻度
private struct QuotaBar: View {
    let used: Double
    let expected: Double?
    let color: Color

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.rail)
                Capsule().fill(color).frame(width: max(6, g.size.width * min(1, used / 100)))
                if let e = expected {
                    Rectangle().fill(Theme.ink2).frame(width: 2, height: 12)
                        .offset(x: min(g.size.width - 2, max(0, g.size.width * e / 100 - 1)))
                }
            }
            .frame(height: 12, alignment: .center)
            .frame(maxHeight: .infinity)
        }
        .frame(height: 12)
        .clipShape(Capsule())
    }
}

/// Claude Code 的额度：把状态栏命令接到 dafeiyu statusline
private struct ClaudeSetupCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.aiUsage
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ProviderBadge(provider: "claude")
                VStack(alignment: .leading, spacing: 2) {
                    Text("接入 Claude Code 的订阅额度").font(.geist(14, .semibold))
                    Text(statusText(m.claudeStatusLine)).font(.uiCaption).foregroundStyle(Theme.ink3)
                }
                Spacer()
            }
            Text("Claude Code 只把 5 小时 / 每周额度交给“状态栏命令”，不写进任何文件。把状态栏命令设成下面这条，它会把额度存下来（只存额度这一项），再显示一行“模型 · 目录 · 5h 23% · 7d 41%”。已经有状态栏命令的话，写成 dafeiyu statusline -- 原来的命令，显示的还是原来的内容。状态栏命令大肥鱼管家不会替你改。")
                .font(.uiCaption).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            Text(m.statusLineSnippet)
                .font(.geistMono(11.5)).foregroundStyle(Theme.ink2).textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.overlay(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack(spacing: 10) {
                Button { m.copy(m.statusLineSnippet, notice: L("已复制，粘贴到 ~/.claude/settings.json 的最外层，重新打开 Claude Code 后生效")) } label: {
                    Label("复制设置", systemImage: "doc.on.doc")
                }
                Button { m.copy(m.statusLineCommand + " -- ", notice: L("已复制命令开头，在后面接上原来的状态栏命令")) } label: {
                    Label("复制命令（接在原来的命令前）", systemImage: "terminal")
                }
                .buttonStyle(StudioButtonStyle(kind: .quiet))
                Spacer()
            }
            Text("用 API Key 或第三方网关登录时，Claude Code 没有订阅额度，状态栏输入里也没有这一项。")
                .font(.uiCaption).foregroundStyle(Theme.ink3)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard()
    }

    func statusText(_ s: AIUsageModel.ClaudeSetup) -> String {
        switch s {
        case .connected: return L("状态栏已接入，下次 Claude Code 刷新状态栏后显示（订阅登录才有额度）")
        case .notConnected(let other): return other ? L("现在用的是别的状态栏命令") : L("还没有设置状态栏命令")
        case .notInstalled, .unknown: return ""
        }
    }
}

// MARK: - Token 消耗

extension AITool {
    /// 圆点、图表里代表这个工具的颜色：Claude 珊瑚、Codex 海蓝、Antigravity 青绿
    /// （三个颜色在红绿色弱下也分得开，深浅两种外观都验过）
    var color: Color {
        switch self {
        case .claude: return Theme.peach
        case .codex: return Theme.whale
        case .antigravity: return Theme.teal
        }
    }

    /// 窄的地方用的短名字
    var shortTitle: String { self == .claude ? "Claude" : title }
}

private struct TokenSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model.aiUsage
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                SectionTitle(title: L("Token 消耗"), detail: L("Claude Code、Codex、Antigravity 的本地会话记录"))
                LeafTabs(options: AIUsageModel.TokenRange.allCases.map { ($0, $0.title) }, selection: $m.range, itemWidth: 76)
                    .fixedSize()
            }
            if let split = m.split, let t = m.tokens {
                if t.tools.isEmpty {
                    Text("没有找到 Claude Code（~/.claude/projects）、Codex（~/.codex/sessions）或 Antigravity（~/.gemini/antigravity-cli）的会话记录。")
                        .font(.uiCallout).foregroundStyle(Theme.ink3)
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading).studioCard()
                } else {
                    if m.partial {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(L("先显示了最近 36 小时的记录，正在读更早的… \(Int(((m.progress ?? 0) * 100).rounded()))%"))
                                .font(.uiCaption).foregroundStyle(Theme.ink2)
                        }
                    }
                    let estimate = m.estimate
                    StatTiles(split: split, estimate: estimate, tools: t.listedTools)
                    CompositionCard(counts: split.total)
                    ChartCard(points: m.points, hourly: m.range == .today, tools: t.listedTools)
                    HStack(alignment: .top, spacing: 14) {
                        ModelsCard(rows: m.models, estimate: estimate)
                        ProjectsCard(rows: m.projects)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("第一次读取会话记录，只统计用量数字…").font(.geist(13, .semibold))
                    ProgressView(value: m.progress ?? 0).tint(Theme.accent)
                    Text("记录有几 GB 时要十几秒；之后只读新增的部分。").font(.uiCaption).foregroundStyle(Theme.ink3)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .studioCard()
            }
        }
    }
}

private struct StatTiles: View {
    let split: AITokenSummary.Split
    let estimate: AIPricing.Estimate
    /// 分开列出的工具（Claude Code、Codex，找到过记录时还有 Antigravity）
    let tools: [AITool]

    /// “Claude $12 · Codex $3”；Antigravity 里用了有价格的模型（Claude）时再加一项
    var costLine: String {
        var parts = ["Claude \(CostFormat.usd(estimate.claude))", "Codex \(CostFormat.usd(estimate.codex))"]
        if estimate.antigravity > 0 { parts.append("Antigravity \(CostFormat.usd(estimate.antigravity))") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        if tools.count > 2 {
            // 三个工具时是六张卡片：一排放得下（每张卡片的字都不用缩、不用截）就放一排，
            // 放不下分两排——合计 / 折算 / 调用一排，各个工具一排
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    totalTile
                    toolTiles
                    costTile
                    callsTile
                }
                VStack(spacing: 14) {
                    HStack(spacing: 14) {
                        totalTile
                        costTile
                        callsTile
                    }
                    HStack(spacing: 14) { toolTiles }
                }
            }
        } else {
            HStack(spacing: 14) {
                totalTile
                toolTiles
                costTile
                callsTile
            }
        }
    }

    var totalTile: some View { tile(L("合计"), split.total, color: Theme.ink) }

    var toolTiles: some View {
        ForEach(tools, id: \.self) { tool in
            tile(tool.title, split[tool], color: tool.color)
        }
    }

    var costTile: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("按 API 价格折算").font(.uiCaption).foregroundStyle(Theme.ink3)
            Text(CostFormat.usd(estimate.total)).font(.geistMono(22, .semibold)).lineLimit(1).minimumScaleFactor(0.6)
            Text(verbatim: costLine)
                .font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard()
        .help(estimate.unpriced.isEmpty ? L("按 Anthropic、OpenAI 的 API 标准价折算，订阅实际不按这个收费")
              : L("没有价格、没算进去：\(estimate.unpriced.joined(separator: ", "))"))
    }

    var callsTile: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("模型调用").font(.uiCaption).foregroundStyle(Theme.ink3)
            Text(TokenFormat.grouped(split.total.requests)).font(.geistMono(22, .semibold)).lineLimit(1).minimumScaleFactor(0.6)
            Text(L("平均每次 \(TokenFormat.short(split.total.requests > 0 ? split.total.total / split.total.requests : 0))"))
                .font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard()
    }

    func tile(_ title: String, _ c: TokenCounts, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if color != Theme.ink { Circle().fill(color).frame(width: 7, height: 7) }
                Text(title).font(.uiCaption).foregroundStyle(Theme.ink3)
            }
            Text(TokenFormat.short(c.total)).font(.geistMono(22, .semibold)).lineLimit(1).minimumScaleFactor(0.6)
            Text(L("输出 \(TokenFormat.short(c.output)) · 缓存读 \(TokenFormat.short(c.cacheRead))"))
                .font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1).minimumScaleFactor(0.85)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard()
    }
}

/// 输入 / 输出 / 缓存写入 / 缓存读取的占比
private struct CompositionCard: View {
    let counts: TokenCounts

    var parts: [(String, Int64, Color)] {
        [(L("输入"), counts.input, Theme.whale), (L("输出"), counts.output, Theme.peach),
         (L("缓存写入"), counts.cacheWrite, Theme.amber), (L("缓存读取"), counts.cacheRead, Theme.mist)]
    }

    var body: some View {
        let total = max(1, counts.total)
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.0) { p in
                        if p.1 > 0 {
                            Rectangle().fill(p.2).frame(width: max(2, (g.size.width - 6) * CGFloat(Double(p.1) / Double(total))))
                        }
                    }
                }
            }
            .frame(height: 10)
            .clipShape(Capsule())
            HStack(spacing: 18) {
                ForEach(parts, id: \.0) { p in
                    HStack(spacing: 6) {
                        Circle().fill(p.2).frame(width: 7, height: 7)
                        Text(p.0).foregroundStyle(Theme.ink3)
                        Text(TokenFormat.short(p.1)).font(.geistMono(11.5, .medium)).foregroundStyle(Theme.ink2)
                        Text(percent(p.1, total)).foregroundStyle(Theme.ink4)
                    }
                    .font(.uiCaption)
                }
                Spacer(minLength: 0)
            }
            Text("缓存读取通常占大头：每次请求都会把对话上下文从缓存里再读一遍，按量计费时它比普通输入便宜得多。")
                .font(.uiCaption).foregroundStyle(Theme.ink4)
        }
        .padding(16)
        .studioCard()
    }

    func percent(_ v: Int64, _ total: Int64) -> String {
        let p = Double(v) / Double(total) * 100
        return p > 0 && p < 1 ? "<1%" : "\(Int(p.rounded()))%"
    }
}

private struct ChartCard: View {
    let points: [AITokenSummary.Point]
    let hourly: Bool
    /// 从下往上叠的顺序（固定：Claude Code、Codex、Antigravity），颜色跟着工具走
    let tools: [AITool]

    /// 一根柱子里的一段
    struct Mark: Identifiable {
        let start: Date
        let tool: AITool
        let from: Double
        let to: Double
        var id: String { "\(start.timeIntervalSince1970)-\(tool.rawValue)" }
    }

    /// 图的高度、画柱子的那部分大约多高（去掉下面的时间轴和图例）
    static let height: CGFloat = 190
    static let plotHeight: CGFloat = 150

    /// 自己叠：相邻两段之间留 2 点的空（不只靠颜色分开），太矮的一段不留空，免得被吃掉
    static func marks(_ points: [AITokenSummary.Point], tools: [AITool], top: Double) -> [Mark] {
        let gap = top * 2 / Double(plotHeight)
        var out: [Mark] = []
        for p in points {
            var base = 0.0
            for tool in tools {
                let value = Double(p[tool])
                guard value > 0 else { continue }
                let lifted = base > 0 && value > gap * 2
                out.append(Mark(start: p.start, tool: tool, from: lifted ? base + gap : base, to: base + value))
                base += value
            }
        }
        return out
    }

    var body: some View {
        let peak = max(Double(points.map(\.total).max() ?? 0), 1)
        let top = peak * 1.12
        VStack(alignment: .leading, spacing: 8) {
            Chart(Self.marks(points, tools: tools, top: top)) { m in
                BarMark(x: .value("时间", m.start, unit: hourly ? .hour : .day),
                        yStart: .value("Token", m.from), yEnd: .value("Token", m.to))
                    .foregroundStyle(by: .value("工具", m.tool.title))
                    .cornerRadius(2)
            }
            .chartForegroundStyleScale(domain: tools.map(\.title), range: tools.map(\.color))
            .chartLegend(position: .bottom, alignment: .leading, spacing: 10) {
                HStack(spacing: 14) {
                    ForEach(tools, id: \.self) { tool in
                        HStack(spacing: 5) {
                            Capsule().fill(tool.color).frame(width: 10, height: 3)
                            Text(verbatim: tool.title).font(.geist(11)).foregroundStyle(Theme.ink3)
                        }
                    }
                }
            }
            .chartYScale(domain: 0...top)
            .chartXAxis {
                AxisMarks(values: .stride(by: hourly ? .hour : .day, count: hourly ? 3 : (points.count > 10 ? 5 : 1))) { v in
                    AxisGridLine().foregroundStyle(Theme.line)
                    AxisValueLabel {
                        if let d = v.as(Date.self) { Text(verbatim: label(d)).font(.geistMono(9.5)).foregroundStyle(Theme.ink4) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                    AxisGridLine().foregroundStyle(Theme.line)
                    AxisValueLabel {
                        Text(verbatim: TokenFormat.short(Int64(v.as(Double.self) ?? 0))).font(.geistMono(9.5)).foregroundStyle(Theme.ink4)
                    }
                }
            }
            .frame(height: Self.height)
        }
        .padding(16)
        .studioCard()
    }

    func label(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = hourly ? "HH:mm" : "M/d"
        return f.string(from: d)
    }
}

private struct ModelsCard: View {
    let rows: [AITokenSummary.ModelRow]
    let estimate: AIPricing.Estimate

    var body: some View {
        let total = max(1, rows.reduce(Int64(0)) { $0 + $1.counts.total })
        VStack(alignment: .leading, spacing: 10) {
            Text("按模型").font(.geist(13, .semibold))
            if rows.isEmpty {
                Text("这段时间没有用过。").font(.uiCallout).foregroundStyle(Theme.ink3)
            }
            ForEach(rows.prefix(8)) { r in
                HStack(spacing: 10) {
                    Circle().fill(r.tool.color).frame(width: 7, height: 7)
                        .help(r.tool.title)
                    Text(verbatim: TokenFormat.modelName(r.model, tool: r.tool)).font(.geist(12.5, .medium)).lineLimit(1)
                        .truncationMode(.middle)
                        .frame(width: 150, alignment: .leading)
                        .help("\(r.tool.title) · \(r.model)")
                    GeometryReader { g in
                        Capsule().fill(r.tool.color.opacity(0.75))
                            .frame(width: max(3, g.size.width * CGFloat(Double(r.counts.total) / Double(total))))
                            .frame(maxHeight: .infinity)
                    }
                    .frame(height: 6)
                    Text(TokenFormat.short(r.counts.total)).font(.geistMono(12, .medium)).foregroundStyle(Theme.ink2)
                        .frame(width: 64, alignment: .trailing)
                    Text(estimate.byModel[r.id].map(CostFormat.usd) ?? "—").font(.geistMono(11.5)).foregroundStyle(Theme.ink3)
                        .frame(width: 64, alignment: .trailing)
                        .help(estimate.byModel[r.id] == nil ? L("没有这个模型的价格") : L("按 API 标准价折算"))
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .studioCard()
    }
}

/// 按项目（会话启动时的工作目录）
private struct ProjectsCard: View {
    let rows: [AITokenSummary.ProjectRow]

    var body: some View {
        let total = max(1, rows.reduce(Int64(0)) { $0 + $1.total })
        VStack(alignment: .leading, spacing: 10) {
            Text("按项目").font(.geist(13, .semibold))
            if rows.isEmpty {
                Text("这段时间没有用过。").font(.uiCallout).foregroundStyle(Theme.ink3)
            }
            ForEach(rows.prefix(8)) { r in
                HStack(spacing: 10) {
                    Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(Theme.ink3)
                    Text(verbatim: r.name.isEmpty ? L("没读到项目目录") : r.name).font(.geist(12.5, .medium)).lineLimit(1)
                        .frame(width: 130, alignment: .leading)
                        .help(r.path.isEmpty ? "" : Paths.display(r.path))
                    GeometryReader { g in
                        // 每个工具一段，段与段之间留 2 点
                        HStack(spacing: 2) {
                            ForEach(AITool.allCases, id: \.self) { tool in
                                if r[tool].total > 0 {
                                    Capsule().fill(tool.color.opacity(0.75))
                                        .frame(width: max(2, (g.size.width - 4) * CGFloat(Double(r[tool].total) / Double(total))))
                                }
                            }
                        }
                        .frame(maxHeight: .infinity)
                    }
                    .frame(height: 6)
                    .help(AITool.allCases.filter { r[$0].total > 0 }.map { "\($0.title) \(TokenFormat.short(r[$0].total))" }.joined(separator: " · "))
                    Text(TokenFormat.short(r.total)).font(.geistMono(12, .medium)).foregroundStyle(Theme.ink2)
                        .frame(width: 64, alignment: .trailing)
                    Text(verbatim: r.costText).font(.geistMono(11.5)).foregroundStyle(Theme.ink3)
                        .frame(width: 64, alignment: .trailing)
                        .help(r.unpricedTokens > 0 ? L("其中 \(TokenFormat.short(r.unpricedTokens)) token 用的模型没有价格，没算进去") : "")
                }
                .contentShape(Rectangle())
                .contextMenu {
                    if !r.path.isEmpty {
                        Button(L("在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r.path)]) }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .studioCard()
    }
}
