import Foundation
import PomeloCore

/// `dafeiyu tasks`：任务看板（和 App、MCP 共用一个文件）。不带子命令时列出“现在该做什么”
enum TasksCommand {
    static let usage = L("""
      tasks [agenda]         任务看板：现在该做什么（逾期、今天到期、进行中、接下来、卡住的）
      tasks list [--all] [--status 状态] [--tag 标签] [--due overdue|today|week] [-q 文字]
                             列出任务（默认没完成的 + 最近 7 天完成的；--all 全部）
      tasks show <id>        一个任务的备注、清单、进展记录
      tasks add "标题" [--due 明天] [--remind "明天 9:00"] [--priority high] [--tag 标签]… [--project 项目]
                       [--notes 备注] [--check 清单项]…
                             新建任务；时间可以写 2026-12-20、2026-12-20T15:00、今天、明天 15:00、+2h、3 天后
      tasks note <id> "进展" [--progress 60] [--check 清单项]…   记一笔进展（待办的会变成进行中）
      tasks move <id> todo|doing|blocked|done   改状态
      tasks done <id> ["收尾的话"]               完成
    """)

    static func run(_ args: [String], json: Bool) {
        var rest = args
        let sub = rest.first.map { $0.hasPrefix("-") ? "list" : $0.lowercased() } ?? "agenda"
        if let first = rest.first, !first.hasPrefix("-") { rest.removeFirst() }
        let opts = Options(rest)
        let store = TaskStore()
        let now = Date()
        let cal = Calendar.current
        do {
            switch sub {
            case "agenda", "next", "today": agenda(store, now: now, cal: cal, json: json)
            case "list", "ls": try list(store, opts, now: now, cal: cal, json: json)
            case "show", "get": try show(store, opts, now: now, cal: cal, json: json)
            case "add", "new", "create": try add(store, opts, now: now, cal: cal, json: json)
            case "note", "log", "progress": try note(store, opts, now: now, cal: cal, json: json)
            case "move", "status", "mv": try move(store, opts, now: now, cal: cal, json: json)
            case "done", "complete", "finish": try done(store, opts, now: now, cal: cal, json: json)
            case "help", "-h", "--help": print(usage)
            default:
                fail(L("不认识的子命令：\(sub)\n") + usage, json: json)
            }
        } catch {
            fail((error as? TaskError)?.description ?? "\(error)", json: json)
        }
    }

    // MARK: 参数

    /// --due 明天 这样的选项（可以重复的收集成数组）和其余的位置参数
    struct Options {
        var values: [String: [String]] = [:]
        var flags = Set<String>()
        var positional: [String] = []
        static let takesValue: Set<String> = ["--due", "--remind", "--priority", "--tag", "--project", "--notes", "--check",
                                              "--progress", "--status", "-q", "--query", "--limit"]

        init(_ args: [String]) {
            var i = 0
            while i < args.count {
                let a = args[i]
                if Self.takesValue.contains(a), i + 1 < args.count {
                    values[a, default: []].append(args[i + 1])
                    i += 2
                } else if a.hasPrefix("--") || (a.hasPrefix("-") && a.count == 2) {
                    flags.insert(a)
                    i += 1
                } else {
                    positional.append(a)
                    i += 1
                }
            }
        }

        func value(_ k: String) -> String? { values[k]?.last }
        func all(_ k: String) -> [String] { values[k] ?? [] }
    }

    static func fail(_ message: String, json: Bool) -> Never {
        if json { JSONOut.fail(message) }
        FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
        exit(1)
    }

    static func requireID(_ o: Options, json: Bool) -> String {
        guard let id = o.positional.first else { fail(L("缺少任务 id（dafeiyu tasks list 里看）"), json: json) }
        return id
    }

    static func due(_ text: String?, now: Date, cal: Calendar) throws -> TaskDue? {
        guard let text else { return nil }
        guard let d = TaskDates.parseDue(text, now: now, calendar: cal) else { throw TaskError.badDate(text) }
        return d
    }

    static func moment(_ text: String?, now: Date, cal: Calendar) throws -> Date? {
        guard let text else { return nil }
        guard let d = TaskDates.parseMoment(text, now: now, calendar: cal) else { throw TaskError.badDate(text) }
        return d
    }

    static func progress(_ o: Options, json: Bool) throws -> Int? {
        guard let s = o.value("--progress") else { return nil }
        guard let n = Int(s.trimmingCharacters(in: CharacterSet(charactersIn: "% "))) else { fail(L("进度要写 0–100 的数字"), json: json) }
        guard (0...100).contains(n) else { throw TaskError.badProgress(n) }
        return n
    }

    // MARK: 输出

    struct One: Encodable {
        let schema = JSONOut.schema
        let task: TaskJSON
    }

    static func emit(_ t: TaskItem, now: Date, cal: Calendar, json: Bool, verb: String) {
        if json {
            JSONOut.emit(One(task: TaskJSON(t, full: true, now: now, calendar: cal)))
        } else {
            print("\(verb)  \(line(t, now: now, cal: cal))")
        }
    }

    static func mark(_ s: TaskStatus) -> String {
        switch s {
        case .todo: return "○"
        case .doing: return "◐"
        case .blocked: return "⊘"
        case .done: return "✓"
        }
    }

    /// 一行：○ k3f9a  标题  高 · 截止 今天 15:00 · 清单 2/5 · 60% · #标签
    static func line(_ t: TaskItem, now: Date, cal: Calendar) -> String {
        var meta: [String] = []
        if t.priority != .none { meta.append(L("\(t.priority.title)优先")) }
        if let due = t.due {
            let text = TaskDates.dueText(due, now: now, calendar: cal)
            meta.append(t.isOverdue(now: now, calendar: cal) ? L("已逾期（\(text)）") : L("截止 \(text)"))
        }
        if let c = t.checklistText { meta.append(L("清单 \(c)")) }
        if t.checklist.isEmpty, t.status != .done, t.percent > 0 { meta.append("\(t.percent)%") }
        if !t.tags.isEmpty { meta.append(t.tags.map { "#" + $0 }.joined(separator: " ")) }
        if t.updatedBy == .mcp { meta.append(L("AI 改过")) }
        return "\(mark(t.status)) \(t.id)  \(t.title)" + (meta.isEmpty ? "" : "  · " + meta.joined(separator: " · "))
    }

    // MARK: 子命令

    struct AgendaOut: Encodable {
        let schema = JSONOut.schema
        let agenda: TaskAgendaJSON
    }

    static func agenda(_ store: TaskStore, now: Date, cal: Calendar, json: Bool) {
        let snap = store.load()
        if json {
            JSONOut.emit(AgendaOut(agenda: TaskAgendaJSON(board: snap.board, now: now, calendar: cal)))
            return
        }
        warnQuarantine(snap)
        let a = snap.board.agenda(now: now, calendar: cal)
        let s = snap.board.summary(now: now, calendar: cal)
        print(L("已逾期 \(s.overdue) · 今天到期 \(s.dueToday) · 进行中 \(s.doing) · 卡住 \(s.blocked) · 本周完成 \(s.doneThisWeek)"))
        let sections: [(String, [TaskItem])] = [(L("已逾期"), a.overdue), (L("今天到期"), a.dueToday), (L("进行中"), a.inProgress),
                                                (L("接下来"), a.nextUp), (L("卡住了"), a.blocked)]
        var any = false
        for (title, list) in sections where !list.isEmpty {
            any = true
            print("\n== \(title)")
            for t in list { print("  " + line(t, now: now, cal: cal)) }
        }
        if !any { print(L("\n没有要做的任务。用 dafeiyu tasks add \"标题\" 新建一个。")) }
    }

    struct ListOut: Encodable {
        let schema = JSONOut.schema
        let tasks: [TaskJSON]
    }

    static func list(_ store: TaskStore, _ o: Options, now: Date, cal: Calendar, json: Bool) throws {
        var q = TaskQuery()
        if o.flags.contains("--all") || o.flags.contains("-a") { q.done = .all }
        if let s = o.value("--status") {
            if s.lowercased() == "open" {
                q.statuses = [.todo, .doing, .blocked]
            } else {
                guard let st = TaskStatus(loose: s) else { fail(L("状态写 todo、doing、blocked、done 或 open"), json: json) }
                q.statuses = [st]
            }
        }
        q.tag = o.value("--tag")
        q.text = o.value("-q") ?? o.value("--query") ?? (o.positional.isEmpty ? nil : o.positional.joined(separator: " "))
        if let d = o.value("--due") {
            guard let w = TaskQuery.DueWindow(rawValue: d.lowercased()) else { fail(L("--due 写 overdue、today、week、scheduled 或 unscheduled"), json: json) }
            q.due = w
        }
        let snap = store.load()
        let board = snap.board
        let list = TaskStatus.allCases.flatMap { board.column($0, from: board.filter(q, now: now, calendar: cal)) }
        if json {
            JSONOut.emit(ListOut(tasks: list.map { TaskJSON($0, full: false, now: now, calendar: cal) }))
            return
        }
        warnQuarantine(snap)
        var last: TaskStatus?
        for t in list {
            if t.status != last {
                print("\n== \(t.status.title)")
                last = t.status
            }
            print("  " + line(t, now: now, cal: cal))
        }
        print(L("\n\(list.count) 个任务") + (q.done == .all ? "" : L("（已完成的只列最近 7 天，--all 列全部）")))
    }

    static func show(_ store: TaskStore, _ o: Options, now: Date, cal: Calendar, json: Bool) throws {
        let ref = requireID(o, json: json)
        let board = store.load().board
        let t = board.tasks[try board.resolve(ref)]
        if json {
            JSONOut.emit(One(task: TaskJSON(t, full: true, now: now, calendar: cal, logLimit: 1000)))
            return
        }
        print(line(t, now: now, cal: cal))
        print(L("  状态 \(t.status.title) · 进度 \(t.percent)% · 新建于 \(TaskDates.short(t.createdAt, calendar: cal))（\(t.createdBy.title)）"))
        if let r = t.remindAt { print(L("  提醒 \(TaskDates.short(r, calendar: cal))")) }
        if let p = t.project { print(L("  项目 \(p)")) }
        if !t.notes.isEmpty {
            print("")
            for l in t.notes.split(separator: "\n", omittingEmptySubsequences: false) { print("  " + l) }
        }
        if !t.checklist.isEmpty {
            print(L("\n  清单"))
            for (n, c) in t.checklist.enumerated() { print("    \(c.done ? "[x]" : "[ ]") \(n + 1). \(c.text)  (\(c.id))") }
        }
        if !t.log.isEmpty {
            print(L("\n  进展"))
            for e in t.log {
                var text = e.text
                if let s = e.status { text = L("→ \(s.title)") + (text.isEmpty ? "" : "  " + text) }
                if let p = e.progress { text += "  (\(p)%)" }
                print("    \(TaskDates.short(e.date, calendar: cal))  [\(e.source.rawValue)]  \(text)")
            }
        }
    }

    static func add(_ store: TaskStore, _ o: Options, now: Date, cal: Calendar, json: Bool) throws {
        let title = o.positional.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { fail(L("缺少标题：dafeiyu tasks add \"标题\""), json: json) }
        var t = TaskItem(id: "", title: title, now: now, source: .cli)
        t.due = try due(o.value("--due"), now: now, cal: cal)
        t.remindAt = try moment(o.value("--remind"), now: now, cal: cal)
        if let p = o.value("--priority") {
            guard let pr = TaskItemPriority(loose: p) else { fail(L("优先级写 none、low、medium 或 high"), json: json) }
            t.priority = pr
        }
        if let s = o.value("--status") {
            guard let st = TaskStatus(loose: s) else { fail(L("状态写 todo、doing、blocked 或 done"), json: json) }
            t.status = st
        }
        t.tags = o.all("--tag").flatMap(TaskBoard.splitTags)
        t.project = o.value("--project")
        t.notes = o.value("--notes") ?? ""
        t.checklist = o.all("--check").map { TaskChecklistItem(id: "", text: $0) }
        t.progress = try progress(o, json: json)
        let r = try store.mutate { $0.insert(t, now: now) }
        emit(r.result, now: now, cal: cal, json: json, verb: L("已新建"))
    }

    static func note(_ store: TaskStore, _ o: Options, now: Date, cal: Calendar, json: Bool) throws {
        let ref = requireID(o, json: json)
        let text = o.positional.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { fail(L("缺少进展内容：dafeiyu tasks note <id> \"做到哪了\""), json: json) }
        let pr = try progress(o, json: json)
        let check = o.all("--check")
        let r = try store.mutate { board in
            try board.logProgress(try board.resolve(ref), note: text, progress: pr, check: check, now: now, source: .cli)
        }
        emit(r.result, now: now, cal: cal, json: json, verb: L("已记下"))
    }

    static func move(_ store: TaskStore, _ o: Options, now: Date, cal: Calendar, json: Bool) throws {
        let ref = requireID(o, json: json)
        guard o.positional.count > 1, let st = TaskStatus(loose: o.positional[1]) else {
            fail(L("要改成什么状态：todo、doing、blocked 或 done"), json: json)
        }
        let note = o.positional.dropFirst(2).joined(separator: " ")
        let r = try store.mutate { board in
            let i = try board.resolve(ref)
            board.changeStatus(i, to: st, now: now, source: .cli, note: note.isEmpty ? nil : note)
            return board.tasks[i]
        }
        emit(r.result, now: now, cal: cal, json: json, verb: L("已改成\(st.title)"))
    }

    static func done(_ store: TaskStore, _ o: Options, now: Date, cal: Calendar, json: Bool) throws {
        let ref = requireID(o, json: json)
        let note = o.positional.dropFirst().joined(separator: " ")
        let r = try store.mutate { board in
            board.complete(try board.resolve(ref), note: note.isEmpty ? nil : note, now: now, source: .cli)
        }
        emit(r.result, now: now, cal: cal, json: json, verb: L("已完成"))
    }

    static func warnQuarantine(_ snap: TaskStore.Snapshot) {
        guard let moved = snap.quarantined else { return }
        FileHandle.standardError.write(L("任务文件读不出来，已另存为 \(Paths.display(moved))，这次从空的开始\n").data(using: .utf8)!)
    }
}
