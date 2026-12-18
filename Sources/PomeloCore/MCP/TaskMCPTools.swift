import Foundation

// MCP 里的任务看板：list_tasks、get_task、task_agenda（只读），create_task、update_task、log_progress、complete_task（写）。
// 写入的工具只改用户自己的任务看板，进展记录里记作“AI 工具（MCP）”；不能删任务（要删在 App 里删）。
// 输出的时间都是带本地时区的 ISO 8601（模型直接能看懂是几点），截止是本地日期（2026-12-20 或 2026-12-20T15:00）。

/// 任务的 JSON（MCP 和命令行 --json 共用；字段只增不改）
public struct TaskJSON: Encodable, Sendable {
    public struct ChecklistItem: Encodable, Sendable {
        let id: String
        let text: String
        let done: Bool
    }

    public struct LogEntry: Encodable, Sendable {
        let date: String
        let source: String
        let text: String?
        let status: String?
        let progress: Int?
    }

    /// 交给了哪个 AI 编程工具、在哪个文件夹 / 分支里干
    public struct AgentRun: Encodable, Sendable {
        let agent: String
        let repo: String
        let worktree: String?
        let branch: String?
        let base: String?
        let startedAt: String
        let worktreeRemovedAt: String?
    }

    let id: String
    let title: String
    let status: String
    let priority: String?
    /// 本地日期：2026-12-20（全天）或 2026-12-20T15:00
    let due: String?
    let overdue: Bool?
    let dueToday: Bool?
    let remindAt: String?
    let tags: [String]?
    let project: String?
    /// 0–100：有清单按清单，没有清单用手动填的
    let progress: Int
    /// “2/5”
    let checklist: String?
    let lastNote: String?
    let updatedAt: String
    let updatedBy: String
    let agentRun: AgentRun?
    // 下面是完整版（get_task、写入工具的返回）才有的
    let notes: String?
    let checklistItems: [ChecklistItem]?
    let log: [LogEntry]?
    let createdAt: String?
    let createdBy: String?
    let completedAt: String?

    public init(_ t: TaskItem, full: Bool, now: Date, calendar: Calendar, logLimit: Int = 30) {
        func iso(_ d: Date) -> String { TaskDates.isoString(d, calendar: calendar) }
        id = t.id
        title = t.title
        status = t.status.rawValue
        priority = t.priority == .none ? nil : t.priority.rawValue
        due = t.due?.text
        let isOverdue = t.isOverdue(now: now, calendar: calendar)
        overdue = isOverdue ? true : nil
        dueToday = !isOverdue && t.status != .done && t.isDueOn(now, calendar: calendar) ? true : nil
        remindAt = t.remindAt.map(iso)
        tags = t.tags.isEmpty ? nil : t.tags
        project = t.project
        progress = t.percent
        checklist = t.checklistText
        lastNote = t.lastNote.map { String($0.text.prefix(full ? 2000 : 200)) }
        updatedAt = iso(t.updatedAt)
        updatedBy = t.updatedBy.rawValue
        agentRun = t.agent.map {
            AgentRun(agent: $0.agent, repo: $0.repo, worktree: $0.worktree, branch: $0.branch, base: $0.base,
                     startedAt: iso($0.startedAt), worktreeRemovedAt: $0.cleanedAt.map(iso))
        }
        if full {
            notes = t.notes.isEmpty ? nil : t.notes
            checklistItems = t.checklist.isEmpty ? nil : t.checklist.map { ChecklistItem(id: $0.id, text: $0.text, done: $0.done) }
            log = t.log.isEmpty ? nil : t.log.suffix(logLimit).map {
                LogEntry(date: iso($0.date), source: $0.source.rawValue, text: $0.text.isEmpty ? nil : $0.text,
                         status: $0.status?.rawValue, progress: $0.progress)
            }
            createdAt = iso(t.createdAt)
            createdBy = t.createdBy.rawValue
            completedAt = t.completedAt.map(iso)
        } else {
            notes = nil
            checklistItems = nil
            log = nil
            createdAt = nil
            createdBy = nil
            completedAt = t.completedAt.map(iso)
        }
    }
}

/// task_agenda 的输出（命令行 dafeiyu tasks --json 也用它）
public struct TaskAgendaJSON: Encodable, Sendable {
    public struct Counts: Encodable, Sendable {
        let overdue: Int
        let dueToday: Int
        let inProgress: Int
        let blocked: Int
        let open: Int
        let doneThisWeek: Int
    }

    let now: String
    let today: String
    let counts: Counts
    /// 先做哪一个（一句话）
    let suggestion: String
    let overdue: [TaskJSON]
    let dueToday: [TaskJSON]
    let inProgress: [TaskJSON]
    let nextUp: [TaskJSON]
    let blocked: [TaskJSON]

    public init(board: TaskBoard, now: Date, calendar: Calendar, nextLimit: Int = 5) {
        let a = board.agenda(now: now, calendar: calendar, nextLimit: nextLimit)
        let s = board.summary(now: now, calendar: calendar)
        func out(_ list: [TaskItem]) -> [TaskJSON] { list.map { TaskJSON($0, full: false, now: now, calendar: calendar) } }
        self.now = TaskDates.isoString(now, calendar: calendar)
        today = TaskDates.due(now, time: false, calendar: calendar).date
        counts = Counts(overdue: s.overdue, dueToday: s.dueToday, inProgress: s.doing, blocked: s.blocked, open: s.open,
                        doneThisWeek: s.doneThisWeek)
        overdue = out(a.overdue)
        dueToday = out(a.dueToday)
        inProgress = out(a.inProgress)
        nextUp = out(a.nextUp)
        blocked = out(a.blocked)
        suggestion = Self.suggest(a, now: now, calendar: calendar)
    }

    static func suggest(_ a: TaskAgenda, now: Date, calendar: Calendar) -> String {
        func name(_ t: TaskItem) -> String { "\(t.id) \"\(t.title)\"" }
        if let t = a.overdue.first {
            return "Start with \(name(t)): it is overdue (due \(t.due?.text ?? "?"))."
                + (a.overdue.count > 1 ? " \(a.overdue.count - 1) more overdue." : "")
        }
        if let t = a.dueToday.first {
            return "Start with \(name(t)): it is due today\(t.due?.time.map { " at \($0)" } ?? "")."
        }
        if let t = a.inProgress.first { return "Continue \(name(t)) (in progress, \(t.percent)% done)." }
        if let t = a.nextUp.first { return "Next up: \(name(t))\(t.priority == .high ? " (high priority)" : "")." }
        if let t = a.blocked.first { return "Everything open is blocked; check what \(name(t)) is waiting for." }
        return "No open tasks."
    }
}

extension PomeloMCP {
    static let statusNames = TaskStatus.allCases.map(\.rawValue)
    static let priorityNames = TaskItemPriority.allCases.map(\.rawValue)
    static let dateHelp = "Local date 2026-12-20, local date-time 2026-12-20T15:00, ISO 8601 with offset, or today / tomorrow / \"tomorrow 15:00\" / +2h / +3d."

    /// 任务看板的工具。store 每次调用时取（设置里的文件可能变），clock / calendar 给测试用
    public static func taskTools(store: @escaping @Sendable () -> TaskStore, clock: @escaping @Sendable () -> Date = { Date() },
                                 calendar: @escaping @Sendable () -> Calendar = { Calendar.current }) -> [MCPTool] {
        [listTasks(store, clock, calendar), getTask(store, clock, calendar), taskAgenda(store, clock, calendar),
         createTask(store, clock, calendar), updateTask(store, clock, calendar), logProgress(store, clock, calendar),
         completeTask(store, clock, calendar)]
    }

    // MARK: 参数

    static func english(_ e: Error) -> String {
        guard let e = e as? TaskError else { return "\(e)" }
        switch e {
        case .notFound(let ref, let c):
            return "No task with id '\(ref)'." + (c.isEmpty ? "" : " Did you mean: \(c.joined(separator: "; "))?")
                + " Call list_tasks (or task_agenda) to see task ids."
        case .ambiguous(let ref, let c):
            return "Several tasks are titled '\(ref)'; pass the id instead: \(c.joined(separator: "; "))."
        case .emptyTitle: return "`title` must not be empty."
        case .checklistItemNotFound(let ref):
            return "The task has no checklist item '\(ref)'. Use the checklist item id (or its exact text) from get_task."
        case .badDate(let s): return "Cannot read the date '\(s)'. \(dateHelp)"
        case .badProgress(let n): return "`progress` must be between 0 and 100 (got \(n))."
        }
    }

    static func status(_ args: MCPArguments, _ key: String) throws -> TaskStatus? {
        guard let s = args.string(key) else { return nil }
        guard let v = TaskStatus(loose: s) else {
            throw MCPToolError("Unknown \(key) '\(s)'. Use one of: \(statusNames.joined(separator: ", ")).")
        }
        return v
    }

    static func priority(_ args: MCPArguments) throws -> TaskItemPriority? {
        guard let s = args.string("priority") else { return nil }
        guard let v = TaskItemPriority(loose: s) else {
            throw MCPToolError("Unknown priority '\(s)'. Use one of: \(priorityNames.joined(separator: ", ")).")
        }
        return v
    }

    static func progress(_ args: MCPArguments) throws -> Int? {
        guard args.has("progress"), !args.isCleared("progress") else { return nil }
        guard let n = args.int("progress") else { throw MCPToolError("`progress` must be an integer between 0 and 100.") }
        guard (0...100).contains(n) else { throw MCPToolError("`progress` must be between 0 and 100 (got \(n)).") }
        return n
    }

    static func due(_ args: MCPArguments, _ key: String, now: Date, calendar: Calendar) throws -> TaskDue? {
        guard let s = args.string(key) else { return nil }
        guard let d = TaskDates.parseDue(s, now: now, calendar: calendar) else {
            throw MCPToolError("Cannot read `\(key)` '\(s)'. \(dateHelp)")
        }
        return d
    }

    static func moment(_ args: MCPArguments, _ key: String, now: Date, calendar: Calendar) throws -> Date? {
        guard let s = args.string(key) else { return nil }
        guard let d = TaskDates.parseMoment(s, now: now, calendar: calendar) else {
            throw MCPToolError("Cannot read `\(key)` '\(s)'. \(dateHelp) A date without a time means 09:00 that day.")
        }
        return d
    }

    static func taskID(_ args: MCPArguments) throws -> String {
        guard let id = args.string("id") else { throw MCPToolError("`id` is required (the task id from list_tasks or task_agenda).") }
        return id
    }

    /// 写入的工具都返回改完的任务（完整版）
    struct TaskResultOut: Encodable {
        let task: TaskJSON
        let note: String?
    }

    static func write(_ store: TaskStore, now: Date, calendar: Calendar, note: String? = nil,
                      _ body: (inout TaskBoard) throws -> TaskItem) throws -> MCPToolResult {
        let r: (result: TaskItem, snapshot: TaskStore.Snapshot)
        do {
            r = try store.mutate(body)
        } catch let e as TaskError {
            throw MCPToolError(english(e))
        }
        let warning = r.snapshot.quarantined.map { "The task file could not be read and was moved aside to \($0); the board started empty." }
        return try .json(TaskResultOut(task: TaskJSON(r.result, full: true, now: now, calendar: calendar),
                                       note: [note, warning].compactMap { $0 }.joined(separator: " ").nilIfEmpty))
    }

    static let idSchema = MCPSchema.string("Task id (from list_tasks / task_agenda), e.g. \"k3f9a\". An exact task title also works if it is unique.")

    // MARK: - list_tasks

    struct ListOut: Encodable {
        struct Counts: Encodable {
            let todo: Int
            let doing: Int
            let blocked: Int
            let done: Int
        }
        let now: String
        let total: Int
        let returned: Int
        let counts: Counts
        let tasks: [TaskJSON]
        let warning: String?
    }

    static func listTasks(_ store: @escaping @Sendable () -> TaskStore, _ clock: @escaping @Sendable () -> Date,
                          _ calendar: @escaping @Sendable () -> Calendar) -> MCPTool {
        MCPTool(
            name: "list_tasks", title: L("任务列表"),
            description: """
            The user's tasks from their Dafeiyu task board (a personal kanban: todo, doing, blocked, done), most urgent first \
            within each status. Each task has an id, title, status, priority, due date, tags, project, progress (0-100, from its \
            checklist when it has one) and the latest progress note. By default lists every open task plus tasks completed in the \
            last 7 days. Filter by status, tag, project, free text (`query` searches title, notes, tags, checklist and notes) or \
            due window. Use get_task for the full notes, checklist and progress log of one task, and task_agenda to decide what \
            to work on next.
            """,
            inputSchema: MCPSchema.object([
                "status": MCPSchema.string("Only tasks with this status. `open` = todo + doing + blocked; `all` also includes old completed tasks.",
                                           oneOf: statusNames + ["open", "all"]),
                "tag": MCPSchema.string("Only tasks with this tag (case-insensitive, # optional)."),
                "project": MCPSchema.string("Only tasks whose project contains this text (a name or a repository path)."),
                "query": MCPSchema.string("Case-insensitive text search; every word must match."),
                "due": MCPSchema.string("Only tasks in this due window: overdue, today (due today, not yet overdue), week (due in the next 7 days), scheduled (has a due date), unscheduled.",
                                        oneOf: TaskQuery.DueWindow.allCases.map(\.rawValue)),
                "include_done": MCPSchema.string("Completed tasks to include when `status` is not given: recent (completed in the last 7 days, default), none, all.",
                                                 oneOf: ["recent", "none", "all"]),
                "limit": MCPSchema.integer("Maximum number of tasks to return (default 50).", minimum: 1, maximum: 500),
            ])
        ) { args in
            let now = clock(), cal = calendar()
            var q = TaskQuery()
            switch args.string("status")?.lowercased() {
            case nil: break
            case "open": q.statuses = [.todo, .doing, .blocked]
            case "all": q.done = .all
            case let s?:
                guard let st = TaskStatus(loose: s) else {
                    throw MCPToolError("Unknown status '\(s)'. Use one of: \((statusNames + ["open", "all"]).joined(separator: ", ")).")
                }
                q.statuses = [st]
                q.done = .all
            }
            if args.string("status") == nil {
                switch args.string("include_done")?.lowercased() ?? "recent" {
                case "recent": q.done = .recent(days: 7)
                case "none": q.done = .none
                case "all": q.done = .all
                case let s: throw MCPToolError("Unknown include_done '\(s)'. Use recent, none or all.")
                }
            }
            q.tag = args.string("tag")
            q.project = args.string("project")
            q.text = args.string("query")
            if let d = args.string("due") {
                guard let w = TaskQuery.DueWindow(rawValue: d.lowercased()) else {
                    throw MCPToolError("Unknown due '\(d)'. Use one of: \(TaskQuery.DueWindow.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                q.due = w
            }
            let snap = store().load()
            let board = snap.board
            // 每一列里按“该先做哪个”排：进行中 → 待办 → 卡住 → 已完成，列内按 agenda 的顺序
            let focus = board.agenda(now: now, calendar: cal, nextLimit: Int.max)
            let rank = Dictionary((focus.focus + focus.blocked).enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            let statusRank: [TaskStatus: Int] = [.doing: 0, .todo: 1, .blocked: 2, .done: 3]
            let list = board.filter(q, now: now, calendar: cal).sorted { a, b in
                let ra = a.isOverdue(now: now, calendar: cal) ? -1 : statusRank[a.status]!
                let rb = b.isOverdue(now: now, calendar: cal) ? -1 : statusRank[b.status]!
                if ra != rb { return ra < rb }
                if a.status == .done { return (a.completedAt ?? .distantPast) > (b.completedAt ?? .distantPast) }
                return (rank[a.id] ?? Int.max) < (rank[b.id] ?? Int.max)
            }
            let limit = min(max(args.int("limit") ?? 50, 1), 500)
            let all = board.tasks
            return try .json(ListOut(
                now: TaskDates.isoString(now, calendar: cal), total: list.count, returned: min(limit, list.count),
                counts: .init(todo: all.filter { $0.status == .todo }.count, doing: all.filter { $0.status == .doing }.count,
                              blocked: all.filter { $0.status == .blocked }.count, done: all.filter { $0.status == .done }.count),
                tasks: list.prefix(limit).map { TaskJSON($0, full: false, now: now, calendar: cal) },
                warning: snap.quarantined.map { "The task file could not be read and was moved aside to \($0); the board started empty." }))
        }
    }

    // MARK: - get_task

    static func getTask(_ store: @escaping @Sendable () -> TaskStore, _ clock: @escaping @Sendable () -> Date,
                        _ calendar: @escaping @Sendable () -> Calendar) -> MCPTool {
        MCPTool(
            name: "get_task", title: L("任务详情"),
            description: """
            Everything about one task on the user's Dafeiyu task board: notes, checklist items with their ids and done state, \
            the progress log (notes and status changes, who made them: app, mcp or cli), due date, reminder, tags, project and \
            timestamps. Read it before working on a task or updating its checklist.
            """,
            inputSchema: MCPSchema.object(["id": idSchema], required: ["id"])
        ) { args in
            let now = clock(), cal = calendar()
            let ref = try taskID(args)
            let board = store().load().board
            do {
                let i = try board.resolve(ref)
                return try .json(TaskJSON(board.tasks[i], full: true, now: now, calendar: cal, logLimit: 100))
            } catch {
                throw MCPToolError(english(error))
            }
        }
    }

    // MARK: - task_agenda

    static func taskAgenda(_ store: @escaping @Sendable () -> TaskStore, _ clock: @escaping @Sendable () -> Date,
                           _ calendar: @escaping @Sendable () -> Calendar) -> MCPTool {
        MCPTool(
            name: "task_agenda", title: L("现在该做什么"),
            description: """
            What the user should work on now, from their Dafeiyu task board: overdue tasks first, then tasks due today, tasks in \
            progress, and the next todo tasks (high priority first, then the soonest due); blocked tasks are listed separately. \
            Includes the current local time, counts and a one-line suggestion. Use it when the user asks what to do next, for a \
            daily plan or a stand-up summary.
            """,
            inputSchema: MCPSchema.object([
                "next_limit": MCPSchema.integer("How many upcoming todo tasks to include in nextUp (default 5).", minimum: 0, maximum: 50),
            ])
        ) { args in
            let now = clock(), cal = calendar()
            let board = store().load().board
            return try .json(TaskAgendaJSON(board: board, now: now, calendar: cal, nextLimit: min(max(args.int("next_limit") ?? 5, 0), 50)))
        }
    }

    // MARK: - create_task

    static func createTask(_ store: @escaping @Sendable () -> TaskStore, _ clock: @escaping @Sendable () -> Date,
                           _ calendar: @escaping @Sendable () -> Calendar) -> MCPTool {
        MCPTool(
            name: "create_task", title: L("新建任务"),
            description: """
            Add a task to the user's Dafeiyu task board, for example when the user asks you to remember, plan or track something, \
            or to break a piece of work into a task with a checklist. If an open task with the same title already exists it is \
            returned instead of creating a duplicate (pass allow_duplicate to create anyway). The user can see it immediately in \
            the Dafeiyu app. Returns the created task with its id.
            """,
            inputSchema: MCPSchema.object([
                "title": MCPSchema.string("Short title of the task."),
                "notes": MCPSchema.string("Longer description (plain text or Markdown)."),
                "status": MCPSchema.string("Initial status (default todo).", oneOf: statusNames),
                "priority": MCPSchema.string("Priority (default none).", oneOf: priorityNames),
                "due": MCPSchema.string("Due date. \(dateHelp)"),
                "remind_at": MCPSchema.string("When to show a macOS notification for this task. \(dateHelp)"),
                "tags": MCPSchema.strings("Tags, e.g. [\"work\", \"release\"]."),
                "project": MCPSchema.string("Project name or local repository path the task belongs to."),
                "checklist": MCPSchema.strings("Checklist items (steps), in order."),
                "progress": MCPSchema.integer("Progress 0-100, only used when there is no checklist.", minimum: 0, maximum: 100),
                "allow_duplicate": MCPSchema.boolean("Create the task even if an open task with the same title exists. Default false."),
            ], required: ["title"]),
            annotations: .localWrite(idempotent: false)
        ) { args in
            let now = clock(), cal = calendar()
            guard let title = args.string("title") else { throw MCPToolError("`title` is required.") }
            var t = TaskItem(id: "", title: title, now: now, source: .mcp)
            t.notes = args.string("notes") ?? ""
            t.status = try status(args, "status") ?? .todo
            t.priority = try priority(args) ?? .none
            t.due = try due(args, "due", now: now, calendar: cal)
            t.remindAt = try moment(args, "remind_at", now: now, calendar: cal)
            t.tags = args.strings("tags") ?? []
            t.project = args.string("project")
            t.checklist = (args.strings("checklist") ?? []).map { TaskChecklistItem(id: "", text: $0) }
            t.progress = try progress(args)
            let allowDuplicate = args.bool("allow_duplicate") == true
            var duplicate = false
            let result = try write(store(), now: now, calendar: cal) { board in
                if !allowDuplicate, let existing = board.tasks.first(where: {
                    $0.status != .done && $0.title.caseInsensitiveCompare(title) == .orderedSame
                }) {
                    duplicate = true
                    return existing
                }
                return board.insert(t, now: now)
            }
            if duplicate {
                var dict = (result.structured as? [String: Any]) ?? [:]
                dict["note"] = "An open task with this title already exists; it was returned instead of creating a duplicate. Pass allow_duplicate: true to create another one."
                dict["created"] = false
                let data = try JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys, .withoutEscapingSlashes])
                return MCPToolResult(text: String(decoding: data, as: UTF8.self), structured: dict)
            }
            return result
        }
    }

    // MARK: - update_task

    static func updateTask(_ store: @escaping @Sendable () -> TaskStore, _ clock: @escaping @Sendable () -> Date,
                           _ calendar: @escaping @Sendable () -> Calendar) -> MCPTool {
        MCPTool(
            name: "update_task", title: L("更新任务"),
            description: """
            Change a task on the user's Dafeiyu task board: title, notes, status (todo / doing / blocked / done), priority, due \
            date, reminder, tags, project, progress, and its checklist (add items, check / uncheck / remove items by id or exact \
            text). Only the fields you pass change; pass null or "" to clear due, remind_at, project or progress. Status changes \
            are recorded in the task's progress log; `note` adds a progress note at the same time. To report progress while \
            working prefer log_progress; to finish a task use complete_task. Returns the updated task.
            """,
            inputSchema: MCPSchema.object([
                "id": idSchema,
                "title": MCPSchema.string("New title."),
                "notes": MCPSchema.string("Replace the notes."),
                "append_notes": MCPSchema.string("Append this text to the notes on a new line."),
                "status": MCPSchema.string("New status.", oneOf: statusNames),
                "priority": MCPSchema.string("New priority.", oneOf: priorityNames),
                "due": MCPSchema.nullableString("New due date, or null / \"\" to remove it. \(dateHelp)"),
                "remind_at": MCPSchema.nullableString("New reminder time, or null / \"\" to remove it. \(dateHelp)"),
                "tags": MCPSchema.strings("Replace all tags."),
                "add_tags": MCPSchema.strings("Tags to add."),
                "remove_tags": MCPSchema.strings("Tags to remove."),
                "project": MCPSchema.nullableString("New project, or null / \"\" to remove it."),
                "progress": ["type": ["integer", "null"], "minimum": 0, "maximum": 100,
                             "description": "Progress 0-100 (used when the task has no checklist), or null to clear."] as [String: Any],
                "checklist_add": MCPSchema.strings("Checklist items to append."),
                "checklist_check": MCPSchema.strings("Checklist items to mark done (ids from get_task, exact text, or 1-based position)."),
                "checklist_uncheck": MCPSchema.strings("Checklist items to mark not done."),
                "checklist_remove": MCPSchema.strings("Checklist items to remove."),
                "note": MCPSchema.string("Also add this note to the progress log."),
            ], required: ["id"]),
            annotations: .localWrite(idempotent: true)
        ) { args in
            let now = clock(), cal = calendar()
            let ref = try taskID(args)
            var p = TaskPatch()
            if args.has("title") {
                guard let t = args.string("title") else { throw MCPToolError("`title` must not be empty.") }
                p.title = t
            }
            if args.has("notes") { p.notes = (args.raw["notes"] as? String) ?? "" }
            p.appendNotes = args.string("append_notes")
            p.status = try status(args, "status")
            p.priority = try priority(args)
            if args.isCleared("due") { p.due = .some(nil) } else if let d = try due(args, "due", now: now, calendar: cal) { p.due = .some(d) }
            if args.isCleared("remind_at") {
                p.remindAt = .some(nil)
            } else if let d = try moment(args, "remind_at", now: now, calendar: cal) {
                p.remindAt = .some(d)
            }
            if args.has("tags") { p.tags = args.strings("tags") ?? [] }
            p.addTags = args.strings("add_tags") ?? []
            p.removeTags = args.strings("remove_tags") ?? []
            if args.isCleared("project") { p.project = .some(nil) } else if let s = args.string("project") { p.project = .some(s) }
            if args.isCleared("progress") { p.progress = .some(nil) } else if let n = try progress(args) { p.progress = .some(n) }
            p.checklistAdd = args.strings("checklist_add") ?? []
            p.checklistCheck = args.strings("checklist_check") ?? []
            p.checklistUncheck = args.strings("checklist_uncheck") ?? []
            p.checklistRemove = args.strings("checklist_remove") ?? []
            p.note = args.string("note")
            guard !p.isEmpty else { throw MCPToolError("Nothing to change: pass at least one field besides `id`.") }
            return try write(store(), now: now, calendar: cal) { board in
                try board.apply(p, to: try board.resolve(ref), now: now, source: .mcp)
            }
        }
    }

    // MARK: - log_progress

    static func logProgress(_ store: @escaping @Sendable () -> TaskStore, _ clock: @escaping @Sendable () -> Date,
                            _ calendar: @escaping @Sendable () -> Calendar) -> MCPTool {
        MCPTool(
            name: "log_progress", title: L("记录进展"),
            description: """
            Add a progress note to a task on the user's Dafeiyu task board — this is how you track progress while you work: call \
            it after each meaningful step with a short note of what was done (and what is next). Optionally tick checklist items \
            (`check`), set a percentage (`progress`, used when the task has no checklist) or change the status (for example \
            blocked, with the reason as the note). A todo task moves to doing automatically. Use complete_task when the work is \
            finished. Returns the updated task.
            """,
            inputSchema: MCPSchema.object([
                "id": idSchema,
                "note": MCPSchema.string("What was done / what is next / what it is waiting for. One or two sentences."),
                "progress": MCPSchema.integer("Progress 0-100 (used when the task has no checklist).", minimum: 0, maximum: 100),
                "check": MCPSchema.strings("Checklist items finished in this step (ids from get_task, exact text, or 1-based position)."),
                "status": MCPSchema.string("Also change the status (todo, doing or blocked; use complete_task for done).",
                                           oneOf: ["todo", "doing", "blocked"]),
            ], required: ["id", "note"]),
            annotations: .localWrite(idempotent: false)
        ) { args in
            let now = clock(), cal = calendar()
            let ref = try taskID(args)
            guard let note = args.string("note") else { throw MCPToolError("`note` is required: say what was done.") }
            let st = try status(args, "status")
            if st == .done { throw MCPToolError("Use complete_task to mark a task done.") }
            let pr = try progress(args)
            let check = args.strings("check") ?? []
            return try write(store(), now: now, calendar: cal) { board in
                try board.logProgress(try board.resolve(ref), note: note, progress: pr, check: check, status: st, now: now, source: .mcp)
            }
        }
    }

    // MARK: - complete_task

    static func completeTask(_ store: @escaping @Sendable () -> TaskStore, _ clock: @escaping @Sendable () -> Date,
                             _ calendar: @escaping @Sendable () -> Calendar) -> MCPTool {
        MCPTool(
            name: "complete_task", title: L("完成任务"),
            description: """
            Mark a task on the user's Dafeiyu task board as done, optionally with a closing note (what was delivered, a link, \
            follow-ups). Its reminders are cancelled. Returns the updated task.
            """,
            inputSchema: MCPSchema.object([
                "id": idSchema,
                "note": MCPSchema.string("Closing note for the progress log."),
            ], required: ["id"]),
            annotations: .localWrite(idempotent: false)
        ) { args in
            let now = clock(), cal = calendar()
            let ref = try taskID(args)
            let note = args.string("note")
            var already = false
            let r = try write(store(), now: now, calendar: cal) { board in
                let i = try board.resolve(ref)
                already = board.tasks[i].status == .done
                if already, note == nil { return board.tasks[i] }
                return board.complete(i, note: note, now: now, source: .mcp)
            }
            guard already else { return r }
            var dict = (r.structured as? [String: Any]) ?? [:]
            dict["note"] = "The task was already done."
            let data = try JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys, .withoutEscapingSlashes])
            return MCPToolResult(text: String(decoding: data, as: UTF8.self), structured: dict)
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
