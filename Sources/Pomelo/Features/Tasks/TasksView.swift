import PomeloCore
import SwiftUI

/// “任务”页：顶上一排数字、筛选，下面是四列看板（待办 / 进行中 / 卡住 / 已完成）
struct TasksView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model.taskBoard
        VStack(spacing: 0) {
            ModuleHeader(section: .tasks) {
                HStack(spacing: 10) {
                    TextField("搜索任务、标签、备注", text: $m.search).textFieldStyle(.roundedBorder).frame(width: 200)
                        .pageSearchField()   // ⌘F
                    Button { m.newTask() } label: { Label("新建任务", systemImage: "plus") }
                        .buttonStyle(StudioButtonStyle(kind: .primary))
                        .keyboardShortcut("n", modifiers: .command)
                        .help(L("新建任务（⌘N）"))
                }
            }
            Group {
                if m.loaded && m.board.tasks.isEmpty {
                    TasksEmptyState()
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        TaskSummaryStrip()
                        TaskFilterBar()
                        TaskColumns()
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 18)
                }
            }
            .pinnedNotice(m.notice, kind: m.noticeIsFailure ? .failure : .info) { m.notice = nil }
        }
        .sheet(item: $m.editor) { state in
            TaskEditorSheet(state: state)
                .background(GlassBackdrop(dim: 0.55, glows: false))
                .momentsAppearance(model.prefs.appearanceMode.colorScheme)
                .environment(model)
        }
        .agentHandoffPresentation(m, model: model)
        .whileOnScreen { visible in m.visibilityChanged(visible) }
    }
}

// MARK: - 顶上一排数字

private struct TaskSummaryStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.taskBoard
        let s = m.summary
        HStack(spacing: 12) {
            tile(L("已逾期"), s.overdue, color: Theme.danger, filter: .overdue)
            tile(L("今天到期"), s.dueToday, color: Theme.warn, filter: .today)
            tile(L("进行中"), s.doing, color: Theme.accent, filter: nil)
            tile(L("本周完成"), s.doneThisWeek, color: Theme.ok, filter: nil)
        }
    }

    private func tile(_ title: String, _ n: Int, color: Color, filter: TaskFilter?) -> some View {
        let m = model.taskBoard
        let body = HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(n > 0 ? color : Theme.ink4).frame(width: 7, height: 7).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            Text(title).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
            Spacer(minLength: 4)
            Text("\(n)").font(.geistMono(20, .semibold)).foregroundStyle(n > 0 ? Theme.ink : Theme.ink3).monospacedDigit()
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .frame(maxWidth: .infinity)
        .studioCard(cornerRadius: 14)
        return Group {
            if let filter {
                Button {
                    withAnimation(Motion.ease) { m.filter = m.filter == filter ? .all : filter }
                } label: { body.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help(L("只看\(title)的任务"))
            } else {
                body
            }
        }
    }
}

// MARK: - 筛选

private struct TaskFilterBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model.taskBoard
        let tags = m.board.allTags.prefix(8)
        var options: [(TaskFilter, String, Int?)] = [
            (.all, L("全部"), m.count(.all)), (.today, L("今天"), m.count(.today)),
            (.overdue, L("已逾期"), m.count(.overdue)), (.week, L("本周"), m.count(.week)),
        ]
        options += tags.map { (TaskFilter.tag($0), "#" + $0, m.count(.tag($0))) }
        return ScrollView(.horizontal, showsIndicators: false) {
            CategoryTabs(options: options, selection: $m.filter)
                .padding(.horizontal, 2)
        }
        .frame(height: 40)
    }
}

// MARK: - 看板

private struct TaskColumns: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(TaskStatus.allCases, id: \.self) { s in
                TaskColumn(status: s)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

extension TaskStatus {
    var color: Color {
        switch self {
        case .todo: return Theme.mist
        case .doing: return Theme.accent
        case .blocked: return Theme.warn
        case .done: return Theme.ok
        }
    }

    var symbol: String {
        switch self {
        case .todo: return "circle"
        case .doing: return "circle.lefthalf.filled"
        case .blocked: return "pause.circle"
        case .done: return "checkmark.circle.fill"
        }
    }
}

private struct TaskColumn: View {
    @Environment(AppModel.self) private var model
    let status: TaskStatus
    @State private var targeted = false

    var body: some View {
        let m = model.taskBoard
        let col = m.column(status)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: status.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(status.color)
                Text(status.title).font(.geist(13, .semibold)).lineLimit(1)
                Text("\(col.items.count)").font(.geistMono(11)).foregroundStyle(Theme.ink3)
                Spacer(minLength: 4)
                if status != .done {
                    Button { m.newTask(status: status) } label: {
                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).frame(width: 22, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.ink3)
                    .help(L("在“\(status.title)”里新建"))
                    .accessibilityLabel(L("在“\(status.title)”里新建"))
                }
            }
            // 已完成那一列没有“+”：固定高度，四列的标题才对得齐
            .frame(height: 22)
            .padding(.horizontal, 4)
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 8) {
                    ForEach(col.items) { t in
                        TaskCard(task: t)
                    }
                    if col.items.isEmpty {
                        Text(status == .done ? L("还没有完成的") : L("拖到这里"))
                            .font(.uiCaption).foregroundStyle(Theme.ink4)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                    }
                    if col.hidden > 0 || (status == .done && m.showOlderDone) {
                        Button(m.showOlderDone ? L("只看最近 7 天") : L("显示更早的 \(col.hidden) 项")) {
                            withAnimation(Motion.ease) { m.showOlderDone.toggle() }
                        }
                        .buttonStyle(StudioButtonStyle(kind: .quiet))
                    }
                }
                .padding(.bottom, 24)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .studioCard(cornerRadius: 16)
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Theme.accent.opacity(targeted ? 0.7 : 0), lineWidth: 1.5)
        }
        // 放在空白处：排到这一列最后
        .dropDestination(for: String.self) { items, _ in
            m.drop(items, to: status, before: nil)
        } isTargeted: { targeted = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("\(status.title)，\(col.items.count) 个任务"))
    }
}

// MARK: - 卡片

struct TaskCard: View {
    @Environment(AppModel.self) private var model
    let task: TaskItem
    @State private var targeted = false
    @State private var confirmDelete = false

    var body: some View {
        let m = model.taskBoard
        let now = m.now
        let cal = m.calendar
        let state = task.dueState(now: now, calendar: cal)
        let done = task.status == .done
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 6) {
                if task.priority != .none && !done {
                    PriorityMark(priority: task.priority).padding(.top, 2)
                }
                Text(task.title)
                    .font(.geist(13, .medium))
                    .foregroundStyle(done ? Theme.ink3 : Theme.ink)
                    .strikethrough(done, color: Theme.ink4)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if task.updatedBy == .mcp {
                    AIBadge()
                }
            }
            let meta = hasMeta
            if meta {
                FlowLayout(spacing: 5, lineSpacing: 5) {
                    if let due = task.due {
                        DueChip(text: TaskDates.dueText(due, now: now, calendar: cal), state: done ? .none : state,
                                timed: due.time != nil)
                    }
                    if task.remindAt.map({ $0 > now }) == true && !done {
                        Image(systemName: "bell").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.ink3)
                            .help(L("提醒：\(TaskDates.short(task.remindAt!, calendar: cal))"))
                    }
                    if let c = task.checklistText {
                        Label(c, systemImage: "checklist").labelStyle(TightLabel())
                            .font(.geistMono(10.5)).foregroundStyle(Theme.ink3)
                    }
                    ForEach(task.tags.prefix(3), id: \.self) { tag in
                        Text("#\(tag)").font(.geist(10.5)).foregroundStyle(Theme.ink3).lineLimit(1)
                    }
                    if let p = task.project {
                        Label(Paths.name(p), systemImage: "folder").labelStyle(TightLabel())
                            .font(.geist(10.5)).foregroundStyle(Theme.ink3).lineLimit(1)
                    }
                    if let run = task.agent { AgentRunChip(run: run) }
                }
            }
            if !done && (task.percent > 0 || !task.checklist.isEmpty) {
                MeterBar(fraction: Double(task.percent) / 100, color: task.status.color, height: 3)
            }
            if let note = task.lastNote, !done || task.status == .done {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: note.source == .mcp ? "sparkles" : "text.bubble")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(note.source == .mcp ? Theme.accent : Theme.ink4)
                        .padding(.top, 2)
                    Text(note.text).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(2)
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 半透明：背景的星空透得过来
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface.opacity(0.62)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(state == .overdue && !done ? Theme.danger.opacity(0.45) : Theme.line, lineWidth: 1))
        // 拖到这张卡片上：放在它前面
        .overlay(alignment: .top) {
            if targeted {
                Capsule().fill(Theme.accent).frame(height: 2.5).offset(y: -5.5).padding(.horizontal, 4)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture { m.edit(task) }
        .draggable(TaskBoardModel.dragPrefix + task.id) {
            Text(task.title).font(.geist(13, .medium)).lineLimit(1)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.raised))
        }
        .dropDestination(for: String.self) { items, _ in
            m.drop(items, to: task.status, before: task.id)
        } isTargeted: { targeted = $0 }
        .contextMenu {
            Button(L("编辑…")) { m.edit(task) }
            if task.status != .done {
                Button(L("标记完成")) { m.setStatus(task.id, .done) }
            }
            Menu(L("移到")) {
                ForEach(TaskStatus.allCases.filter { $0 != task.status }, id: \.self) { s in
                    Button(s.title) { m.setStatus(task.id, s) }
                }
            }
            Divider()
            if let run = task.agent, run.hasLiveWorktree {
                Button(L("在编辑器中打开 worktree")) { m.openAgentWorktree(task, terminal: false) }
                Button(L("在终端中打开 worktree")) { m.openAgentWorktree(task, terminal: true) }
                Button(L("合并后清理…")) { m.requestAgentCleanup(task) }
            } else if task.status != .done {
                Button(L("交给 AI…")) { m.startHandoff(task) }
            }
            Divider()
            Button(L("复制 id")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(task.id, forType: .string)
            }
            Divider()
            Button(L("删除…"), role: .destructive) { confirmDelete = true }
        }
        .confirmationDialog(L("删除“\(task.title)”？"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(L("删除"), role: .destructive) { m.delete(task.id) }
            Button(L("取消"), role: .cancel) {}
        } message: {
            Text("清单和进展记录会一起删掉，不能恢复。")
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { m.edit(task) }
    }

    private var hasMeta: Bool {
        task.due != nil || task.checklistText != nil || !task.tags.isEmpty || task.project != nil || task.agent != nil
            || (task.remindAt.map { $0 > model.taskBoard.now } == true && task.status != .done)
    }
}

/// 图标和字挨得近一点的 Label
struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.font(.system(size: 9, weight: .semibold))
            configuration.title
        }
    }
}

/// 优先级：三格信号（高 = 三格、红；中 = 两格、琥珀；低 = 一格、灰）
struct PriorityMark: View {
    let priority: TaskItemPriority

    var body: some View {
        Image(systemName: "cellularbars", variableValue: Double(priority.rank) / 3)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .help(L("优先级：\(priority.title)"))
            .accessibilityLabel(L("优先级：\(priority.title)"))
    }

    private var color: Color {
        switch priority {
        case .high: return Theme.danger
        case .medium: return Theme.warn
        default: return Theme.ink3
        }
    }
}

/// 最近一次是 AI 工具（MCP）改的
struct AIBadge: View {
    var body: some View {
        Text(verbatim: "AI")
            .font(.geistMono(9.5, .semibold))
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(Capsule().fill(Theme.accent.opacity(0.14)))
            .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.3), lineWidth: 1))
            .help(L("最近一次是 AI 工具通过 MCP 改的"))
            .accessibilityLabel(L("最近一次是 AI 工具通过 MCP 改的"))
    }
}

/// 截止日期的小牌子：逾期红、今天 / 明天琥珀，其余灰
struct DueChip: View {
    let text: String
    let state: TaskDueState
    var timed = false

    var body: some View {
        let color: Color = state == .overdue ? Theme.danger : (state == .today || state == .tomorrow) ? Theme.warn : Theme.ink3
        HStack(spacing: 3) {
            Image(systemName: state == .overdue ? "exclamationmark.circle" : (timed ? "clock" : "calendar"))
                .font(.system(size: 9, weight: .semibold))
            Text(text).lineLimit(1)
        }
        .font(.geist(10.5, .medium))
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .frame(height: 18)
        .background(Capsule().fill(state == .later || state == .none ? Theme.overlay(0.06) : color.opacity(0.13)))
        .help(state == .overdue ? L("已逾期") : L("截止"))
    }
}

// MARK: - 空的看板

private struct TasksEmptyState: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            HeroIcon(symbol: "checklist")
            Text("还没有任务").font(.geist(17, .semibold))
            Text("把要做的事记在这里：截止日期、提醒、清单和进展都在一张卡片上，拖动卡片改状态。也可以让 Claude Code、Cursor、Codex 等 AI 工具通过 MCP 帮你列任务、提醒你该做什么、边做边记进展（在 设置 › 开发 › AI 工具接入 里接入）。")
                .font(.uiCallout).foregroundStyle(Theme.ink3).multilineTextAlignment(.center)
                .frame(maxWidth: 460)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button { model.taskBoard.newTask() } label: { Label("新建任务", systemImage: "plus") }
                    .buttonStyle(StudioButtonStyle(kind: .primary))
                Button("接入 AI 工具") {
                    model.settingsTab = .dev
                    model.section = .settings
                }
            }
            .padding(.top, 4)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
