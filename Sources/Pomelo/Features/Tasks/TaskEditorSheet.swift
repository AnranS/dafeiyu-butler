import PomeloCore
import SwiftUI

/// 新建 / 编辑任务的框。改的是一份草稿，点“保存”才写进看板：
/// 只写在框里改过的地方，编辑期间 AI 工具记的进展、改的别的字段都还在（见 TaskBoard.saveEdit）
struct TaskEditorSheet: View {
    @Environment(AppModel.self) private var model
    let state: TaskEditorState
    @State private var draft: TaskItem
    @State private var tagsText: String
    @State private var newItem = ""
    @State private var newNote = ""
    @State private var confirmDelete = false
    @FocusState private var titleFocused: Bool

    init(state: TaskEditorState) {
        self.state = state
        _draft = State(initialValue: state.draft)
        _tagsText = State(initialValue: state.draft.tags.joined(separator: ", "))
    }

    private var cal: Calendar { Calendar.current }

    var body: some View {
        let m = model.taskBoard
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding([.horizontal, .top], 22)
                .padding(.bottom, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TextField("要做什么？", text: $draft.title, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.geist(18, .semibold))
                        .lineLimit(1...3)
                        .focused($titleFocused)
                        .padding(.vertical, 8)
                        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
                    fields
                    if let run = (state.original.flatMap { m.board.task($0.id) } ?? draft).agent {
                        AgentRunSection(task: draft, run: run)
                    }
                    notesSection
                    checklistSection
                    logSection
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 18)
            }
            Divider().overlay(Theme.line)
            footer(m)
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
        }
        .frame(width: 600)
        .frame(minHeight: 520, idealHeight: 680, maxHeight: 760)
        .onAppear { if state.isNew { titleFocused = true } }
        .confirmationDialog(L("删除“\(draft.title)”？"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(L("删除"), role: .destructive) {
                if let id = state.original?.id { m.delete(id) }
            }
            Button(L("取消"), role: .cancel) {}
        } message: {
            Text("清单和进展记录会一起删掉，不能恢复。")
        }
    }

    // MARK: 顶部

    private var header: some View {
        HStack(spacing: 12) {
            SymbolTile(symbol: state.isNew ? "plus" : draft.status.symbol, size: 36, color: draft.status.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.isNew ? L("新建任务") : L("编辑任务")).font(.uiTitle3)
                Text(metaLine).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
            }
            Spacer()
            if draft.updatedBy == .mcp && !state.isNew { AIBadge() }
        }
    }

    private var metaLine: String {
        if state.isNew { return L("保存后 AI 工具也能看到它（id \(draft.id)）") }
        var parts = ["#\(draft.id)", L("\(TaskDates.short(draft.createdAt, calendar: cal)) \(draft.createdBy.shortTitle)新建")]
        if draft.updatedAt > draft.createdAt.addingTimeInterval(1) {
            parts.append(L("\(DateText.relative(draft.updatedAt))\(draft.updatedBy.shortTitle)改过"))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: 状态、优先级、截止、提醒、标签、项目

    private var fields: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
            GridRow {
                label(L("状态"))
                LeafTabs(options: TaskStatus.allCases.map { ($0, $0.title) }, selection: $draft.status)
            }
            GridRow {
                label(L("优先级"))
                LeafTabs(options: TaskItemPriority.allCases.map { ($0, $0.title) }, selection: $draft.priority)
            }
            GridRow {
                label(L("截止"))
                HStack(spacing: 10) {
                    Toggle(isOn: hasDue) { EmptyView() }.labelsHidden()
                    if draft.due != nil {
                        DatePicker("", selection: dueDate, displayedComponents: .date)
                            .labelsHidden().datePickerStyle(.field).fixedSize()
                        Toggle(isOn: dueHasTime) { Text("具体时间").font(.uiCallout) }
                            .toggleStyle(.checkbox)
                        if draft.due?.time != nil {
                            DatePicker("", selection: dueDate, displayedComponents: .hourAndMinute)
                                .labelsHidden().datePickerStyle(.field).fixedSize()
                        }
                    } else {
                        Text("没有截止日期").font(.uiCallout).foregroundStyle(Theme.ink3)
                    }
                    Spacer(minLength: 0)
                }
            }
            GridRow {
                label(L("提醒"))
                HStack(spacing: 10) {
                    Toggle(isOn: hasReminder) { EmptyView() }.labelsHidden()
                    if draft.remindAt != nil {
                        DatePicker("", selection: reminder, displayedComponents: [.date, .hourAndMinute])
                            .labelsHidden().datePickerStyle(.field).fixedSize()
                        Menu {
                            Button(L("1 小时后")) { draft.remindAt = Date().addingTimeInterval(3600) }
                            Button(L("今晚 8 点")) { draft.remindAt = at(day: 0, hour: 20) }
                            Button(L("明天早上 9 点")) { draft.remindAt = at(day: 1, hour: 9) }
                            if let start = draft.due?.start(cal) {
                                Button(L("截止前一天 9 点")) {
                                    draft.remindAt = cal.date(bySettingHour: 9, minute: 0, second: 0,
                                                              of: cal.date(byAdding: .day, value: -1, to: start) ?? start)
                                }
                            }
                        } label: { Image(systemName: "clock.arrow.circlepath") }
                        .menuStyle(.borderlessButton).fixedSize()
                        .help(L("常用的提醒时间"))
                    } else {
                        Text(draft.due?.time != nil ? L("到截止时间提醒") : L("不提醒")).font(.uiCallout).foregroundStyle(Theme.ink3)
                    }
                    Spacer(minLength: 0)
                }
            }
            GridRow {
                label(L("标签"))
                TextField("用逗号或空格分开，比如 工作, 发布", text: $tagsText)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: tagsText) { _, v in draft.tags = TaskBoard.splitTags(v) }
            }
            GridRow {
                label(L("所属项目"))
                TextField("项目名或本机仓库的路径（可选）", text: Binding(get: { draft.project ?? "" }, set: {
                    let t = $0.trimmingCharacters(in: .whitespaces)
                    draft.project = t.isEmpty ? nil : $0
                }))
                .textFieldStyle(.roundedBorder)
            }
        }
    }

    private func label(_ s: String) -> some View {
        Text(s).font(.uiCallout).foregroundStyle(Theme.ink2).frame(width: 56, alignment: .leading)
            .gridColumnAlignment(.leading)
    }

    private func at(day: Int, hour: Int) -> Date? {
        let base = cal.date(byAdding: .day, value: day, to: Date()) ?? Date()
        return cal.date(bySettingHour: hour, minute: 0, second: 0, of: base)
    }

    private var hasDue: Binding<Bool> {
        Binding(get: { draft.due != nil }, set: { on in
            draft.due = on ? TaskDates.due(cal.date(byAdding: .day, value: 1, to: Date()) ?? Date(), time: false, calendar: cal) : nil
        })
    }

    private var dueDate: Binding<Date> {
        Binding(get: { draft.due?.start(cal) ?? Date() }, set: { d in
            draft.due = TaskDates.due(d, time: draft.due?.time != nil, calendar: cal)
        })
    }

    private var dueHasTime: Binding<Bool> {
        Binding(get: { draft.due?.time != nil }, set: { on in
            guard let due = draft.due, let day = due.dayStart(cal) else { return }
            let at = on ? (cal.date(bySettingHour: 18, minute: 0, second: 0, of: day) ?? day) : day
            draft.due = TaskDates.due(at, time: on, calendar: cal)
        })
    }

    private var hasReminder: Binding<Bool> {
        Binding(get: { draft.remindAt != nil }, set: { on in
            if !on { draft.remindAt = nil; return }
            // 有截止就默认截止那天早上 9 点（已经过了就一小时后），没有就一小时后
            let soon = cal.date(bySetting: .minute, value: 0, of: Date().addingTimeInterval(3600)) ?? Date().addingTimeInterval(3600)
            if let day = draft.due?.dayStart(cal), let nine = cal.date(bySettingHour: 9, minute: 0, second: 0, of: day), nine > Date() {
                draft.remindAt = nine
            } else {
                draft.remindAt = soon
            }
        })
    }

    private var reminder: Binding<Date> {
        Binding(get: { draft.remindAt ?? Date() }, set: { draft.remindAt = $0 })
    }

    // MARK: 备注

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle(L("备注"))
            TextEditor(text: $draft.notes)
                .font(.uiBody)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .padding(8)
                .frame(minHeight: 64, maxHeight: 140)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        }
    }

    private func sectionTitle(_ s: String, detail: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(s).font(.geist(13, .semibold))
            if let detail { Text(detail).font(.uiCaption).foregroundStyle(Theme.ink3) }
            Spacer()
        }
    }

    // MARK: 清单、进度

    private var checklistSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(L("清单"), detail: draft.checklistText.map { L("完成 \($0) · \(draft.percent)%") }
                         ?? L("拆成几步，勾掉的比例就是进度"))
            ForEach(Array(draft.checklist.enumerated()), id: \.element.id) { i, item in
                HStack(spacing: 10) {
                    Checkbox(state: item.done ? .on : .off, label: item.text) { draft.checklist[i].done.toggle() }
                    TextField("", text: Binding(get: { draft.checklist[safe: i]?.text ?? "" },
                                                set: { if draft.checklist.indices.contains(i) { draft.checklist[i].text = $0 } }))
                        .textFieldStyle(.plain)
                        .foregroundStyle(item.done ? Theme.ink3 : Theme.ink)
                    Menu {
                        Button(L("上移")) { moveItem(i, by: -1) }.disabled(i == 0)
                        Button(L("下移")) { moveItem(i, by: 1) }.disabled(i == draft.checklist.count - 1)
                        Divider()
                        Button(L("删除"), role: .destructive) { draft.checklist.remove(at: i) }
                    } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .foregroundStyle(Theme.ink3)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.surface))
            }
            HStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink3)
                TextField("添加一项，回车", text: $newItem)
                    .textFieldStyle(.plain)
                    .onSubmit(addItem)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            if draft.checklist.isEmpty {
                HStack(spacing: 12) {
                    Text("进度").font(.uiCallout).foregroundStyle(Theme.ink2)
                    // 不用 step：带 step 的滑块会画一排刻度，太碎；松手的值按 5% 取整
                    Slider(value: Binding(get: { Double(draft.progress ?? 0) }, set: { draft.progress = Int(($0 / 5).rounded()) * 5 }),
                           in: 0...100)
                    Text("\(draft.progress ?? 0)%").font(.geistMono(12)).foregroundStyle(Theme.ink2).frame(width: 40, alignment: .trailing)
                }
                .padding(.top, 2)
            }
        }
    }

    private func addItem() {
        let text = newItem.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft.checklist.append(TaskChecklistItem(id: TaskIDs.make(length: 3, avoiding: Set(draft.checklist.map(\.id))), text: text))
        newItem = ""
    }

    private func moveItem(_ i: Int, by d: Int) {
        let j = i + d
        guard draft.checklist.indices.contains(i), draft.checklist.indices.contains(j) else { return }
        draft.checklist.swapAt(i, j)
    }

    // MARK: 进展记录

    private var logSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(L("进展"), detail: L("AI 工具记的也在这里"))
            HStack(spacing: 8) {
                TextField("记一笔进展：做到哪了、下一步、卡在哪", text: $newNote)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addNote)
                Button(L("记下"), action: addNote).disabled(newNote.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if draft.log.isEmpty {
                Text("还没有记录。改状态、记进展都会留在这里。").font(.uiCaption).foregroundStyle(Theme.ink4)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(draft.log.enumerated().reversed()), id: \.offset) { _, e in
                    LogRow(entry: e)
                }
            }
        }
    }

    private func addNote() {
        let text = newNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft.log.append(TaskLogEntry(date: Date(), text: text, source: .app))
        newNote = ""
    }

    // MARK: 底部

    /// 框里现在的样子（还没按回车的清单项、进展也算上）
    private var currentState: TaskEditorState {
        var d = draft
        let pendingItem = newItem.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pendingItem.isEmpty {
            d.checklist.append(TaskChecklistItem(id: TaskIDs.make(length: 3, avoiding: Set(d.checklist.map(\.id))), text: pendingItem))
        }
        let pendingNote = newNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pendingNote.isEmpty { d.log.append(TaskLogEntry(date: Date(), text: pendingNote, source: .app)) }
        d.tags = TaskBoard.splitTags(tagsText)
        var s = state
        s.draft = d
        return s
    }

    private func footer(_ m: TaskBoardModel) -> some View {
        HStack(spacing: 10) {
            if !state.isNew {
                Button(role: .destructive) { confirmDelete = true } label: { Label(L("删除"), systemImage: "trash") }
                    .buttonStyle(StudioButtonStyle(kind: .quiet))
                if draft.agent?.hasLiveWorktree != true && draft.status != .done {
                    Button { m.startHandoffFromEditor(currentState) } label: { Label(L("交给 AI…"), systemImage: "sparkles") }
                        .buttonStyle(StudioButtonStyle(kind: .quiet))
                        .help(L("新建一个 worktree，在终端里让 Claude Code / Codex 带着这个任务开工（会先保存框里的改动）"))
                        .disabled(draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Spacer()
            if draft.title.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("先写个标题").font(.uiCaption).foregroundStyle(Theme.ink3)
            }
            Button(L("取消")) { m.editor = nil }
                .keyboardShortcut(.cancelAction)
            Button(state.isNew ? L("添加") : L("保存")) { m.save(currentState) }
            .buttonStyle(StudioButtonStyle(kind: .primary))
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
            .help(L("⌘↩ 保存"))
        }
    }
}

/// 进展记录的一行：时间、谁记的、状态变化、内容
private struct LogRow: View {
    let entry: TaskLogEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(TaskDates.short(entry.date, calendar: .current))
                .font(.geistMono(10.5)).foregroundStyle(Theme.ink3)
                .frame(width: 106, alignment: .leading)
            Image(systemName: entry.source == .mcp ? "sparkles" : entry.source == .cli ? "terminal" : "person")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(entry.source == .mcp ? Theme.accent : Theme.ink3)
                .frame(width: 14)
                .help(entry.source.title)
            VStack(alignment: .leading, spacing: 2) {
                if let s = entry.status {
                    HStack(spacing: 4) {
                        Image(systemName: s.symbol).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(s.color)
                        Text(L("移到\(s.title)")).font(.uiCaption.weight(.medium)).foregroundStyle(Theme.ink2)
                        if let p = entry.progress { Text(verbatim: "· \(p)%").font(.uiCaption).foregroundStyle(Theme.ink3) }
                    }
                }
                if !entry.text.isEmpty {
                    Text(entry.text).font(.uiCallout).foregroundStyle(Theme.ink).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if entry.status == nil, let p = entry.progress {
                    Text(L("进度 \(p)%")).font(.uiCaption).foregroundStyle(Theme.ink3)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
