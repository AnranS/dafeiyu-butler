import Foundation

// 看板上的操作（新建、改、移动、记进展、完成）和查询（筛选、“现在该做什么”、统计）。
// 都是纯函数：时间和日历从外面传进来，单元测试里用固定的“现在”和时区。

/// 改一个任务的哪些地方（MCP 的 update_task、命令行、App 的快捷操作共用）。nil = 不改
public struct TaskPatch: Sendable {
    public var title: String?
    public var notes: String?
    /// 接在备注后面（另起一行）
    public var appendNotes: String?
    public var status: TaskStatus?
    public var priority: TaskItemPriority?
    /// .some(nil) = 清掉截止
    public var due: TaskDue??
    /// .some(nil) = 清掉提醒
    public var remindAt: Date??
    /// 整个换掉
    public var tags: [String]?
    public var addTags: [String] = []
    public var removeTags: [String] = []
    /// .some(nil) = 清掉项目
    public var project: String??
    /// .some(nil) = 清掉手动进度
    public var progress: Int??
    public var checklistAdd: [String] = []
    /// 清单项的 id 或文字
    public var checklistCheck: [String] = []
    public var checklistUncheck: [String] = []
    public var checklistRemove: [String] = []
    /// 顺便记一笔进展
    public var note: String?

    public init() {}

    public var isEmpty: Bool {
        title == nil && notes == nil && appendNotes == nil && status == nil && priority == nil && due == nil && remindAt == nil
            && tags == nil && addTags.isEmpty && removeTags.isEmpty && project == nil && progress == nil && checklistAdd.isEmpty
            && checklistCheck.isEmpty && checklistUncheck.isEmpty && checklistRemove.isEmpty && note == nil
    }
}

/// 截止的远近（卡片上截止日期的颜色）
public enum TaskDueState: Sendable {
    case overdue, today, tomorrow, later, none
}

/// 列表的筛选
public struct TaskQuery: Sendable {
    public enum DueWindow: String, CaseIterable, Sendable {
        /// 已逾期
        case overdue
        /// 今天到期（还没逾期的）
        case today
        /// 今天起 7 天内到期（不含已逾期）
        case week
        /// 有截止日期
        case scheduled
        /// 没有截止日期
        case unscheduled
    }

    public enum DoneScope: Sendable, Equatable {
        /// 不要已完成的
        case none
        /// 最近几天完成的
        case recent(days: Int)
        case all
    }

    public var statuses: Set<TaskStatus>?
    public var tag: String?
    public var text: String?
    public var due: DueWindow?
    public var project: String?
    public var done: DoneScope

    public init(statuses: Set<TaskStatus>? = nil, tag: String? = nil, text: String? = nil, due: DueWindow? = nil,
                project: String? = nil, done: DoneScope = .recent(days: 7)) {
        self.statuses = statuses
        self.tag = tag
        self.text = text
        self.due = due
        self.project = project
        self.done = done
    }
}

/// “现在该做什么”
public struct TaskAgenda: Sendable {
    public var overdue: [TaskItem] = []
    public var dueToday: [TaskItem] = []
    public var inProgress: [TaskItem] = []
    /// 接下来可以做的待办：高优先级在前，再按截止早晚
    public var nextUp: [TaskItem] = []
    /// 卡住的，单独列
    public var blocked: [TaskItem] = []

    /// 按先后排好的（不含卡住的）：逾期 → 今天到期 → 进行中 → 待办
    public var focus: [TaskItem] { overdue + dueToday + inProgress + nextUp }
}

/// 页面顶上那一排数字
public struct TaskSummary: Equatable, Sendable {
    public var overdue = 0
    public var dueToday = 0
    public var doing = 0
    public var blocked = 0
    public var open = 0
    public var doneThisWeek = 0
}

public enum TaskIDs {
    /// 不含 0 / 1 / i / l / o，念出来、抄下来都不会认错
    static let alphabet = Array("23456789abcdefghjkmnpqrstuvwxyz")

    public static func make(length: Int, avoiding taken: Set<String>) -> String {
        var rng = SystemRandomNumberGenerator()
        while true {
            let id = String((0..<length).map { _ in alphabet[Int(rng.next(upperBound: UInt64(alphabet.count)))] })
            if !taken.contains(id) { return id }
        }
    }
}

extension TaskBoard {
    // MARK: 找任务

    public func task(_ id: String) -> TaskItem? { tasks.first { $0.id == id } }

    /// 按 id 找（不分大小写，可以带 #）；找不到再按标题找（完全一样、而且只有一个）
    public func resolve(_ ref: String) throws -> Int {
        var key = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.hasPrefix("#") { key.removeFirst() }
        if let i = tasks.firstIndex(where: { $0.id.caseInsensitiveCompare(key) == .orderedSame }) { return i }
        let same = tasks.indices.filter { tasks[$0].title.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(key) == .orderedSame }
        if same.count == 1 { return same[0] }
        if same.count > 1 { throw TaskError.ambiguous(ref, candidates: same.prefix(6).map { "\(tasks[$0].id) \(tasks[$0].title)" }) }
        let near = key.isEmpty ? [] : tasks.filter { $0.title.localizedCaseInsensitiveContains(key) }
        throw TaskError.notFound(ref, candidates: near.prefix(5).map { "\($0.id) \($0.title)" })
    }

    public func newTaskID() -> String { TaskIDs.make(length: 5, avoiding: Set(tasks.map(\.id))) }

    // MARK: 新建

    /// 放进看板：排在这一列最上面；直接建成“已完成”的记下完成时间
    @discardableResult
    public mutating func insert(_ task: TaskItem, now: Date) -> TaskItem {
        var t = task
        if t.id.isEmpty || tasks.contains(where: { $0.id == t.id }) { t.id = newTaskID() }
        t.title = t.title.trimmingCharacters(in: .whitespacesAndNewlines)
        t.tags = Self.cleanTags(t.tags)
        for i in t.checklist.indices where t.checklist[i].id.isEmpty {
            t.checklist[i].id = TaskIDs.make(length: 3, avoiding: Set(t.checklist.map(\.id)))
        }
        t.order = topOrder(of: t.status)
        if t.status == .done && t.completedAt == nil { t.completedAt = now }
        if t.status != .done { t.completedAt = nil }
        tasks.append(t)
        return t
    }

    // MARK: 改

    /// 按 patch 改一个任务，返回改完的样子
    @discardableResult
    public mutating func apply(_ patch: TaskPatch, to index: Int, now: Date, source: TaskSource) throws -> TaskItem {
        var t = tasks[index]
        if let title = patch.title {
            let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { throw TaskError.emptyTitle }
            t.title = clean
        }
        if let notes = patch.notes { t.notes = notes }
        if let more = patch.appendNotes?.trimmingCharacters(in: .whitespacesAndNewlines), !more.isEmpty {
            t.notes = t.notes.isEmpty ? more : t.notes + "\n" + more
        }
        if let p = patch.priority { t.priority = p }
        if let due = patch.due { t.due = due }
        if let r = patch.remindAt { t.remindAt = r }
        if let tags = patch.tags { t.tags = Self.cleanTags(tags) }
        if !patch.addTags.isEmpty { t.tags = Self.cleanTags(t.tags + patch.addTags) }
        if !patch.removeTags.isEmpty {
            let drop = Set(patch.removeTags.map { Self.tagKey($0) })
            t.tags.removeAll { drop.contains(Self.tagKey($0)) }
        }
        if let project = patch.project {
            let clean = project?.trimmingCharacters(in: .whitespacesAndNewlines)
            t.project = clean?.isEmpty == false ? clean : nil
        }
        if let progress = patch.progress {
            if let p = progress, !(0...100).contains(p) { throw TaskError.badProgress(p) }
            t.progress = progress
        }
        // 清单：先删、再勾 / 取消勾、最后加（同一次里加的项可以按文字勾上）
        for ref in patch.checklistRemove {
            let i = try Self.checklistIndex(ref, in: t.checklist)
            t.checklist.remove(at: i)
        }
        for text in patch.checklistAdd {
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            t.checklist.append(TaskChecklistItem(id: TaskIDs.make(length: 3, avoiding: Set(t.checklist.map(\.id))), text: clean))
        }
        for ref in patch.checklistCheck { t.checklist[try Self.checklistIndex(ref, in: t.checklist)].done = true }
        for ref in patch.checklistUncheck { t.checklist[try Self.checklistIndex(ref, in: t.checklist)].done = false }
        t.updatedAt = now
        t.updatedBy = source
        tasks[index] = t
        let note = patch.note?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let status = patch.status, status != t.status {
            changeStatus(index, to: status, now: now, source: source, note: note, progress: patch.progress ?? nil)
        } else if let note, !note.isEmpty {
            tasks[index].log.append(TaskLogEntry(date: now, text: note, source: source, progress: patch.progress ?? nil))
        }
        return tasks[index]
    }

    /// 改状态：完成时记下完成时间，移出“已完成”时清掉；排到新那一列的最上面；进展记录里记一笔
    public mutating func changeStatus(_ index: Int, to status: TaskStatus, now: Date, source: TaskSource,
                                      note: String? = nil, progress: Int? = nil) {
        let old = tasks[index].status
        guard old != status else {
            if let note, !note.isEmpty {
                tasks[index].log.append(TaskLogEntry(date: now, text: note, source: source, progress: progress))
                tasks[index].updatedAt = now
                tasks[index].updatedBy = source
            }
            return
        }
        let top = topOrder(of: status)
        tasks[index].status = status
        tasks[index].completedAt = status == .done ? now : nil
        tasks[index].order = top
        tasks[index].updatedAt = now
        tasks[index].updatedBy = source
        tasks[index].log.append(TaskLogEntry(date: now, text: note ?? "", source: source, status: status, progress: progress))
    }

    /// 拖动：放到某一列、排在 before 这个任务前面（nil = 这一列最后）
    public mutating func move(_ id: String, to status: TaskStatus, before: String?, now: Date, source: TaskSource) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        if tasks[i].status != status { changeStatus(i, to: status, now: now, source: source) }
        // 这一列（除了自己）按现在的顺序
        let column = tasks.indices.filter { tasks[$0].status == status && $0 != i }.sorted { tasks[$0].order < tasks[$1].order }
        let newOrder: Double
        if let before, let pos = column.firstIndex(where: { tasks[$0].id == before }) {
            // 夹缝太小了（来回拖了很多次）：整列先重新编号
            if pos > 0, tasks[column[pos]].order - tasks[column[pos - 1]].order < 1e-6 {
                for (n, j) in column.enumerated() { tasks[j].order = Double(n) }
            }
            let next = tasks[column[pos]].order
            let prev = pos > 0 ? tasks[column[pos - 1]].order : next - 2
            newOrder = (prev + next) / 2
        } else {
            newOrder = (column.last.map { tasks[$0].order } ?? 0) + 1
        }
        if tasks[i].order != newOrder {
            tasks[i].order = newOrder
            tasks[i].updatedAt = now
            tasks[i].updatedBy = source
        }
    }

    @discardableResult
    public mutating func remove(_ id: String) -> TaskItem? {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return nil }
        return tasks.remove(at: i)
    }

    /// 记一笔进展：可以顺便填进度、勾掉清单项、改状态。还没开始（待办）的任务记了进展就算开始了（进行中）
    @discardableResult
    public mutating func logProgress(_ index: Int, note: String, progress: Int? = nil, check: [String] = [],
                                     status: TaskStatus? = nil, now: Date, source: TaskSource) throws -> TaskItem {
        var patch = TaskPatch()
        if let progress { patch.progress = .some(progress) }
        patch.checklistCheck = check
        patch.note = note
        let target = status ?? (tasks[index].status == .todo ? .doing : nil)
        patch.status = target
        return try apply(patch, to: index, now: now, source: source)
    }

    @discardableResult
    public mutating func complete(_ index: Int, note: String? = nil, now: Date, source: TaskSource) -> TaskItem {
        changeStatus(index, to: .done, now: now, source: source, note: note?.trimmingCharacters(in: .whitespacesAndNewlines))
        return tasks[index]
    }

    /// App 的编辑框点“保存”：只把在框里改过的地方写上去（original → edited），
    /// 编辑期间 AI 工具改了的别的地方、新记的进展都还在。original 为 nil 是新建
    @discardableResult
    public mutating func saveEdit(original: TaskItem?, edited: TaskItem, now: Date, source: TaskSource) -> TaskItem? {
        guard let original, let i = tasks.firstIndex(where: { $0.id == original.id }) else {
            // 新建（或者编辑期间别处把它删了：当成新建）
            var t = edited
            t.createdAt = original?.createdAt ?? now
            t.updatedAt = now
            t.createdBy = original?.createdBy ?? source
            t.updatedBy = source
            return insert(t, now: now)
        }
        var t = tasks[i]
        var changed = false
        func take<V: Equatable>(_ kp: WritableKeyPath<TaskItem, V>) {
            if edited[keyPath: kp] != original[keyPath: kp] {
                t[keyPath: kp] = edited[keyPath: kp]
                changed = true
            }
        }
        take(\.title)
        take(\.notes)
        take(\.priority)
        take(\.due)
        take(\.remindAt)
        take(\.tags)
        take(\.project)
        take(\.progress)
        // 清单：按 id 对比——框里删了的删掉、新加的加上、改了字或勾选的改过来，顺序变了按框里的顺序
        if edited.checklist != original.checklist {
            changed = true
            let before = Dictionary(original.checklist.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let after = Dictionary(edited.checklist.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var list = t.checklist.filter { before[$0.id] == nil || after[$0.id] != nil }
            for j in list.indices {
                if let e = after[list[j].id], let o = before[list[j].id], e != o { list[j] = e }
            }
            for e in edited.checklist where before[e.id] == nil && !list.contains(where: { $0.id == e.id }) { list.append(e) }
            // 只有框里真的调过顺序（两边都有的那些项先后变了）才按框里的排；只是增删的话保持看板上的顺序
            let both = Set(original.checklist.map(\.id)).intersection(edited.checklist.map(\.id))
            if original.checklist.map(\.id).filter(both.contains) != edited.checklist.map(\.id).filter(both.contains) {
                let rank = Dictionary(edited.checklist.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
                list = list.enumerated().sorted { (rank[$0.element.id] ?? Int.max, $0.offset) < (rank[$1.element.id] ?? Int.max, $1.offset) }
                    .map(\.element)
            }
            t.checklist = list
        }
        // 框里新记的进展接在后面
        if edited.log.count > original.log.count {
            t.log.append(contentsOf: edited.log.dropFirst(original.log.count))
            changed = true
        }
        t.tags = Self.cleanTags(t.tags)
        if changed {
            t.updatedAt = now
            t.updatedBy = source
        }
        tasks[i] = t
        if edited.status != original.status { changeStatus(i, to: edited.status, now: now, source: source) }
        return tasks[i]
    }

    // MARK: 小工具

    /// 这一列最上面的位置
    func topOrder(of status: TaskStatus) -> Double {
        (tasks.filter { $0.status == status }.map(\.order).min() ?? 1) - 1
    }

    static func tagKey(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("#") { t.removeFirst() }
        return t.lowercased()
    }

    /// 去掉空的、#、重复的（不分大小写，留第一次写的样子）
    public static func cleanTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in tags {
            var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.hasPrefix("#") { t.removeFirst() }
            t = t.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, seen.insert(t.lowercased()).inserted else { continue }
            out.append(t)
        }
        return out
    }

    /// “a, b，c” → ["a", "b", "c"]
    public static func splitTags(_ text: String) -> [String] {
        cleanTags(text.components(separatedBy: CharacterSet(charactersIn: ",，、;；\n")).flatMap { $0.split(separator: " ").map(String.init) })  // l10n:keep 分隔符
    }

    static func checklistIndex(_ ref: String, in list: [TaskChecklistItem]) throws -> Int {
        let key = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = list.firstIndex(where: { $0.id.caseInsensitiveCompare(key) == .orderedSame }) { return i }
        if let i = list.firstIndex(where: { $0.text.caseInsensitiveCompare(key) == .orderedSame }) { return i }
        // 序号（从 1 开始）
        if let n = Int(key), n >= 1, n <= list.count { return n - 1 }
        throw TaskError.checklistItemNotFound(ref)
    }

    /// 所有用过的标签（按用的次数）
    public var allTags: [String] {
        var counts: [String: (name: String, count: Int)] = [:]
        for t in tasks {
            for tag in t.tags {
                let k = tag.lowercased()
                counts[k] = (counts[k]?.name ?? tag, (counts[k]?.count ?? 0) + 1)
            }
        }
        return counts.values.sorted { ($0.count, $1.name) > ($1.count, $0.name) }.map(\.name)
    }
}

// MARK: - 查询

extension TaskItem {
    public func isOverdue(now: Date, calendar: Calendar) -> Bool {
        guard status != .done, let deadline = due?.deadline(calendar) else { return false }
        return now >= deadline
    }

    /// 截止日期是今天（逾期了的也算）
    public func isDueOn(_ day: Date, calendar: Calendar) -> Bool {
        guard let start = due?.dayStart(calendar) else { return false }
        return calendar.isDate(start, inSameDayAs: day)
    }

    public func dueState(now: Date, calendar: Calendar) -> TaskDueState {
        guard let due, let start = due.dayStart(calendar) else { return .none }
        if isOverdue(now: now, calendar: calendar) { return .overdue }
        if calendar.isDate(start, inSameDayAs: now) { return .today }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(start, inSameDayAs: tomorrow) { return .tomorrow }
        return .later
    }

    /// 文字搜索：标题、备注、标签、项目、清单、进展
    public func matches(_ text: String) -> Bool {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        if id.caseInsensitiveCompare(q.hasPrefix("#") ? String(q.dropFirst()) : q) == .orderedSame { return true }
        let fields = [title, notes, project ?? ""] + tags + checklist.map(\.text) + log.map(\.text)
        return q.split(separator: " ").allSatisfy { word in fields.contains { $0.localizedCaseInsensitiveContains(word) } }
    }
}

extension TaskBoard {
    public func filter(_ q: TaskQuery, now: Date, calendar: Calendar) -> [TaskItem] {
        let today = calendar.startOfDay(for: now)
        let weekEnd = calendar.date(byAdding: .day, value: 7, to: today) ?? today
        return tasks.filter { t in
            if let s = q.statuses, !s.contains(t.status) { return false }
            if t.status == .done {
                switch q.done {
                case .none: if q.statuses?.contains(.done) != true { return false }
                case .recent(let days):
                    // 明确要已完成的时候不限时间
                    if q.statuses?.contains(.done) != true {
                        guard let at = t.completedAt, now.timeIntervalSince(at) <= Double(days) * 86_400 else { return false }
                    }
                case .all: break
                }
            }
            if let tag = q.tag, !t.tags.contains(where: { Self.tagKey($0) == Self.tagKey(tag) }) { return false }
            if let p = q.project?.lowercased(), !(t.project?.lowercased().contains(p) ?? false) { return false }
            if let text = q.text, !t.matches(text) { return false }
            if let w = q.due {
                switch w {
                case .overdue: if !t.isOverdue(now: now, calendar: calendar) { return false }
                case .today: if t.status == .done || !t.isDueOn(now, calendar: calendar) || t.isOverdue(now: now, calendar: calendar) { return false }
                case .week:
                    guard t.status != .done, let start = t.due?.dayStart(calendar), start >= today, start < weekEnd,
                          !t.isOverdue(now: now, calendar: calendar) else { return false }
                case .scheduled: if t.due == nil { return false }
                case .unscheduled: if t.due != nil { return false }
                }
            }
            return true
        }
    }

    /// 截止早的在前（没有截止的最后）
    static func dueAscending(_ a: TaskItem, _ b: TaskItem, _ calendar: Calendar) -> Bool? {
        let da = a.due?.start(calendar), db = b.due?.start(calendar)
        switch (da, db) {
        case let (x?, y?) where x != y: return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return nil
        }
    }

    /// “现在该做什么”：逾期 → 今天到期 → 进行中 → 待办（高优先级在前，再按截止早晚）；卡住的单独列
    public func agenda(now: Date, calendar: Calendar, nextLimit: Int = 5) -> TaskAgenda {
        var a = TaskAgenda()
        var used = Set<String>()
        let open = tasks.filter { $0.status != .done }
        a.blocked = open.filter { $0.status == .blocked }.sorted { x, y in
            if x.priority != y.priority { return x.priority > y.priority }
            return Self.dueAscending(x, y, calendar) ?? (x.order < y.order)
        }
        let active = open.filter { $0.status != .blocked }
        a.overdue = active.filter { $0.isOverdue(now: now, calendar: calendar) }.sorted { x, y in
            Self.dueAscending(x, y, calendar) ?? (x.priority != y.priority ? x.priority > y.priority : x.order < y.order)
        }
        used.formUnion(a.overdue.map(\.id))
        a.dueToday = active.filter { !used.contains($0.id) && $0.isDueOn(now, calendar: calendar) }.sorted { x, y in
            // 有具体时间的按时间，全天的排在后面；再按优先级
            switch (x.due?.time, y.due?.time) {
            case let (p?, q?) where p != q: return p < q
            case (_?, nil): return true
            case (nil, _?): return false
            default: return x.priority != y.priority ? x.priority > y.priority : x.order < y.order
            }
        }
        used.formUnion(a.dueToday.map(\.id))
        a.inProgress = active.filter { !used.contains($0.id) && $0.status == .doing }.sorted { x, y in
            if x.priority != y.priority { return x.priority > y.priority }
            return Self.dueAscending(x, y, calendar) ?? (x.updatedAt > y.updatedAt)
        }
        used.formUnion(a.inProgress.map(\.id))
        let todo = active.filter { !used.contains($0.id) && $0.status == .todo }.sorted { x, y in
            if x.priority != y.priority { return x.priority > y.priority }
            return Self.dueAscending(x, y, calendar) ?? (x.order < y.order)
        }
        a.nextUp = Array(todo.prefix(max(0, nextLimit)))
        return a
    }

    public func summary(now: Date, calendar: Calendar) -> TaskSummary {
        var s = TaskSummary()
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? calendar.startOfDay(for: now)
        for t in tasks {
            if t.status == .done {
                if let at = t.completedAt, at >= weekStart { s.doneThisWeek += 1 }
                continue
            }
            s.open += 1
            if t.isOverdue(now: now, calendar: calendar) {
                s.overdue += 1
            } else if t.isDueOn(now, calendar: calendar) {
                s.dueToday += 1
            }
            if t.status == .doing { s.doing += 1 }
            if t.status == .blocked { s.blocked += 1 }
        }
        return s
    }

    /// 看板上一列的顺序：已完成按完成时间（新的在上），其余按手动顺序
    public func column(_ status: TaskStatus, from list: [TaskItem]? = nil) -> [TaskItem] {
        let items = (list ?? tasks).filter { $0.status == status }
        if status == .done {
            return items.sorted { ($0.completedAt ?? $0.updatedAt) > ($1.completedAt ?? $1.updatedAt) }
        }
        return items.sorted { $0.order != $1.order ? $0.order < $1.order : $0.createdAt > $1.createdAt }
    }
}
