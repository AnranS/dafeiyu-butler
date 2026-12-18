import AppKit
import PomeloCore
import SwiftUI

/// 数据库：视图标签、工具栏（搜索、筛选、排序、字段）、表格或看板
struct DatabaseView: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    @State private var showFilter = false
    @State private var showSort = false
    @State private var showFields = false
    @State private var renamingView: String?
    @State private var viewName = ""

    var body: some View {
        let m = model.notes
        let schema = m.schema(of: dbID)
        let view = m.currentView(of: dbID)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                ForEach(m.views(of: dbID)) { v in viewTab(v, active: v.id == view.id) }
                Menu {
                    ForEach(NoteViewType.allCases, id: \.self) { t in
                        Button { m.addView(dbID, type: t) } label: { Label(t.title, systemImage: t.symbol) }
                    }
                } label: {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(L("加一个视图"))
                Spacer(minLength: 12)
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 10.5)).foregroundStyle(Theme.ink3)
                    TextField(L("搜索"), text: Binding(get: { m.databaseSearch[dbID] ?? "" }, set: { m.databaseSearch[dbID] = $0 }))
                        .textFieldStyle(.plain).font(.uiCallout).frame(width: 120)
                }
                .padding(.horizontal, 8).frame(height: 26)
                .background(Theme.overlay(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                toolbarButton(L("筛选"), "line.3.horizontal.decrease", count: view.filters.count) { showFilter = true }
                    .popover(isPresented: $showFilter, arrowEdge: .bottom) { FilterEditor(dbID: dbID) }
                toolbarButton(L("排序"), "arrow.up.arrow.down", count: view.sorts.count) { showSort = true }
                    .popover(isPresented: $showSort, arrowEdge: .bottom) { SortEditor(dbID: dbID) }
                toolbarButton(L("字段"), "slider.horizontal.3", count: view.hidden.count) { showFields = true }
                    .popover(isPresented: $showFields, arrowEdge: .bottom) { FieldsEditor(dbID: dbID) }
                Button { m.addRow(dbID) } label: { Label(L("新建"), systemImage: "plus") }
                    .buttonStyle(StudioButtonStyle(kind: .primary))
            }
            let rows = m.rows(of: dbID)
            if view.type == .board {
                DatabaseBoard(dbID: dbID, schema: schema, view: view, rows: rows)
            } else {
                DatabaseTable(dbID: dbID, schema: schema, view: view, rows: rows)
            }
        }
    }

    private func viewTab(_ v: NoteView, active: Bool) -> some View {
        let m = model.notes
        return Button { m.activeView[dbID] = v.id } label: {
            HStack(spacing: 5) {
                Image(systemName: v.type.symbol).font(.system(size: 10.5))
                Text(verbatim: v.name).font(.uiCallout.weight(active ? .semibold : .regular))
            }
            .foregroundStyle(active ? Theme.ink : Theme.ink3)
            .padding(.horizontal, 10).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(active ? Theme.overlay(0.08) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(L("重命名")) { viewName = v.name; renamingView = v.id }
            if v.type == .board {
                Menu(L("按哪个字段分列")) {
                    ForEach(m.schema(of: dbID).filter { $0.type == .select }) { p in
                        Button(p.name) {
                            m.activeView[dbID] = v.id
                            m.updateView(dbID) { $0.groupBy = p.id }
                        }
                    }
                }
            }
            if m.views(of: dbID).count > 1 {
                Divider()
                Button(L("删除视图"), role: .destructive) { m.deleteView(dbID, v.id) }
            }
        }
        .popover(isPresented: Binding(get: { renamingView == v.id }, set: { if !$0 { renamingView = nil } }), arrowEdge: .bottom) {
            TextField(L("视图名"), text: $viewName)
                .textFieldStyle(.roundedBorder).frame(width: 180).padding(10)
                .onSubmit {
                    m.renameView(dbID, v.id, to: viewName)
                    renamingView = nil
                }
        }
    }

    private func toolbarButton(_ title: String, _ symbol: String, count: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 10.5))
                Text(verbatim: title).font(.uiCallout)
                if count > 0 { Text(verbatim: "\(count)").font(.geistMono(10.5)).foregroundStyle(Theme.accent) }
            }
            .foregroundStyle(count > 0 ? Theme.ink : Theme.ink3)
            .padding(.horizontal, 8).frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 颜色

extension NoteColor {
    var color: Color {
        switch self {
        case .gray: return Theme.ink3
        case .brown: return Color(hue: 0.07, saturation: 0.45, brightness: 0.7)
        case .orange: return Theme.orange
        case .yellow: return Theme.amber
        case .green: return Theme.green
        case .blue: return Theme.blue
        case .purple: return Theme.purple
        case .pink: return Theme.pink
        case .red: return Theme.danger
        }
    }

    var title: String {
        switch self {
        case .gray: return L("灰色")
        case .brown: return L("棕色")
        case .orange: return L("橙色")
        case .yellow: return L("黄色")
        case .green: return L("绿色")
        case .blue: return L("蓝色")
        case .purple: return L("紫色")
        case .pink: return L("粉色")
        case .red: return L("红色")
        }
    }
}

/// 选项的小标签
struct OptionChip: View {
    let option: NoteSelectOption

    var body: some View {
        Text(verbatim: option.name)
            .font(.geist(11.5, .medium)).lineLimit(1)
            .foregroundStyle(option.color.color)
            .padding(.horizontal, 7).frame(height: 20)
            .background(option.color.color.opacity(0.16), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

// MARK: - 表格

private struct DatabaseTable: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    let schema: [NoteProperty]
    let view: NoteView
    let rows: [NotePage]

    static func width(_ p: NoteProperty) -> CGFloat {
        switch p.type {
        case .title: return 280
        case .checkbox: return 84
        case .number: return 110
        case .date: return 150
        case .multiSelect: return 220
        default: return 180
        }
    }

    var body: some View {
        let m = model.notes
        let props = schema.filter { $0.type == .title || !view.hidden.contains($0.id) }
        let visible = NoteDatabase.query(rows, schema: schema, view: view, search: m.databaseSearch[dbID] ?? "")
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(props) { p in
                        HeaderCell(dbID: dbID, prop: p).frame(width: Self.width(p), alignment: .leading)
                    }
                    Menu {
                        ForEach(NotePropertyType.addable, id: \.self) { t in
                            Button { m.addProperty(dbID, type: t) } label: { Label(t.title, systemImage: t.symbol) }
                        }
                    } label: {
                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).frame(width: 34, height: 30)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help(L("加一个字段"))
                }
                Rectangle().fill(Theme.line).frame(height: 1)
                ForEach(visible) { row in
                    TableRowView(dbID: dbID, row: row, props: props)
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
                Button { m.addRow(dbID) } label: {
                    Label(L("新建"), systemImage: "plus").font(.uiCallout).foregroundStyle(Theme.ink3)
                        .padding(.horizontal, 8).frame(height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if visible.count != rows.count {
                    Text(L("显示 \(visible.count) / \(rows.count) 行（筛选、搜索隐藏了其余的）")).font(.uiCaption).foregroundStyle(Theme.ink3)
                        .padding(.horizontal, 8)
                }
            }
            .padding(.bottom, 8)
        }
    }
}

private struct HeaderCell: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    let prop: NoteProperty
    @State private var renaming = false
    @State private var name = ""

    var body: some View {
        let m = model.notes
        Menu {
            Button(L("重命名")) { name = prop.name; renaming = true }
            if prop.type != .title {
                Menu(L("类型")) {
                    ForEach(NotePropertyType.addable, id: \.self) { t in
                        Button { m.changeType(dbID, prop.id, to: t) } label: { Label(t.title, systemImage: t.symbol) }
                    }
                }
            }
            Button(L("升序排列")) { m.updateView(dbID) { $0.sorts = [NoteSort(prop: prop.id, ascending: true)] } }
            Button(L("降序排列")) { m.updateView(dbID) { $0.sorts = [NoteSort(prop: prop.id, ascending: false)] } }
            if prop.type != .title {
                Button(L("在这个视图里隐藏")) { m.updateView(dbID) { $0.hidden.append(prop.id) } }
                Divider()
                Button(L("删除字段"), role: .destructive) { confirmDelete(m) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: prop.type.symbol).font(.system(size: 10.5))
                Text(verbatim: prop.name).font(.uiCallout).lineLimit(1)
            }
            .foregroundStyle(Theme.ink3)
            .padding(.horizontal, 8).frame(height: 30)
            .contentShape(Rectangle())
        }
        // 普通按钮的样子：不让系统把表头的字染成主题色
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .popover(isPresented: $renaming, arrowEdge: .bottom) {
            TextField(L("字段名"), text: $name)
                .textFieldStyle(.roundedBorder).frame(width: 180).padding(10)
                .onSubmit {
                    m.renameProperty(dbID, prop.id, to: name)
                    renaming = false
                }
        }
    }

    private func confirmDelete(_ m: NotesModel) {
        let alert = NSAlert()
        alert.messageText = L("删除字段“\(prop.name)”？")
        alert.informativeText = L("每一行在这个字段上的值都会去掉。")
        alert.addButton(withTitle: L("删除"))
        alert.addButton(withTitle: L("取消"))
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn { m.deleteProperty(dbID, prop.id) }
    }
}

private struct TableRowView: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    let row: NotePage
    let props: [NoteProperty]
    @State private var hover = false

    var body: some View {
        let m = model.notes
        HStack(spacing: 0) {
            ForEach(props) { p in
                Group {
                    if p.type == .title {
                        HStack(spacing: 4) {
                            PropertyCell(dbID: dbID, rowID: row.id, prop: p)
                            Button { m.open(row.id) } label: {
                                Label(L("打开"), systemImage: "arrow.up.left.and.arrow.down.right").font(.uiCaption2)
                                    .padding(.horizontal, 6).frame(height: 20)
                                    .background(Theme.overlay(0.08), in: RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain).foregroundStyle(Theme.ink2)
                            .opacity(hover ? 1 : 0)
                            .padding(.trailing, 6)
                        }
                    } else {
                        PropertyCell(dbID: dbID, rowID: row.id, prop: p)
                    }
                }
                .frame(width: DatabaseTable.width(p), alignment: .leading)
            }
        }
        .frame(minHeight: 34)
        .background(hover ? Theme.overlay(0.03) : .clear)
        .onHover { hover = $0 }
        .contextMenu {
            Button(L("打开")) { m.open(row.id) }
            Button(L("删除这一行"), role: .destructive) { m.trashPage(row.id) }
        }
    }
}

// MARK: - 单元格（表格、看板卡片、行页面顶部共用）

struct PropertyCell: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    let rowID: String
    let prop: NoteProperty
    var compact = false
    /// 数字靠右（表格里）；行页面顶部的字段区里靠左
    var numbersTrailing = true
    @State private var editing = false
    @State private var showDate = false

    var body: some View {
        let m = model.notes
        let row = m.library[rowID] ?? (m.editing?.id == rowID ? m.editing : nil)
        let value = row.flatMap { NoteDatabase.value($0, prop) }
        Group {
            switch prop.type {
            case .title, .text, .url, .number:
                TextField(prop.type == .title ? L("无标题") : "", text: Binding(
                    get: { value.flatMap { NoteDatabase.display($0, prop) } ?? "" },
                    set: { new in
                        let trimmed = new
                        switch prop.type {
                        case .number:
                            let t = trimmed.trimmingCharacters(in: .whitespaces)
                            if t.isEmpty { m.setValue(nil, row: rowID, prop: prop) } else if let n = Double(t) { m.setValue(.number(n), row: rowID, prop: prop) }
                        default:
                            m.setValue(trimmed.isEmpty && prop.type != .title ? nil : .text(trimmed), row: rowID, prop: prop)
                        }
                    }))
                    .textFieldStyle(.plain)
                    .font(prop.type == .title ? .uiCallout.weight(.medium) : .uiCallout)
                    .multilineTextAlignment(prop.type == .number && numbersTrailing ? .trailing : .leading)
                    .padding(.horizontal, 8)
                    .overlay(alignment: .trailing) {
                        if prop.type == .url, let s = value?.text, let url = URL(string: s), url.scheme?.hasPrefix("http") == true {
                            Button { NSWorkspace.shared.open(url) } label: { Image(systemName: "arrow.up.right.square") }
                                .buttonStyle(.plain).foregroundStyle(Theme.accent).padding(.trailing, 6)
                        }
                    }
            case .checkbox:
                Toggle("", isOn: Binding(get: { value?.bool ?? false }, set: { m.setValue(.bool($0), row: rowID, prop: prop) }))
                    .toggleStyle(.checkbox).labelsHidden().padding(.horizontal, 8)
            case .select, .multiSelect:
                Button { editing = true } label: {
                    HStack(spacing: 4) {
                        let ids = prop.type == .select ? (value?.text.map { [$0] } ?? []) : (value?.list ?? [])
                        ForEach(ids, id: \.self) { id in
                            if let o = prop.option(id) { OptionChip(option: o) }
                        }
                        if ids.isEmpty { Text(verbatim: compact ? "" : "—").foregroundStyle(Theme.ink4) }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).frame(minHeight: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $editing, arrowEdge: .bottom) { OptionPicker(dbID: dbID, rowID: rowID, prop: prop) }
            case .date:
                Button { showDate = true } label: {
                    Text(verbatim: value.flatMap { NoteDatabase.display($0, prop) } ?? (compact ? "" : "—"))
                        .font(.uiCallout).monospacedDigit()
                        .foregroundStyle(value == nil ? Theme.ink4 : Theme.ink)
                        .padding(.horizontal, 8).frame(minHeight: 28, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showDate, arrowEdge: .bottom) { DateEditor(rowID: rowID, prop: prop, value: value?.text) }
            }
        }
    }
}

/// 选单选 / 多选的选项：可以搜、回车新建
private struct OptionPicker: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    let rowID: String
    let prop: NoteProperty
    @State private var text = ""

    var body: some View {
        let m = model.notes
        let current = m.schema(of: dbID).first { $0.id == prop.id } ?? prop
        let row = m.library[rowID]
        let selected = Set(row.flatMap { NoteDatabase.value($0, current) }.map { $0.list ?? ($0.text.map { [$0] } ?? []) } ?? [])
        let filtered = current.options.filter { text.isEmpty || $0.name.localizedCaseInsensitiveContains(text) }
        VStack(alignment: .leading, spacing: 8) {
            TextField(L("搜索或新建选项"), text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit { choose(name: text, current: current) }
            ForEach(filtered) { o in
                Button { toggle(o.id, current: current, selected: selected) } label: {
                    HStack {
                        OptionChip(option: o)
                        Spacer()
                        if selected.contains(o.id) { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    ForEach(NoteColor.allCases, id: \.self) { c in
                        Button(c.title) { recolor(o.id, c) }
                    }
                }
            }
            if !text.isEmpty, !current.options.contains(where: { $0.name == text }) {
                Button { choose(name: text, current: current) } label: {
                    Label(L("新建“\(text)”"), systemImage: "plus").font(.uiCallout)
                }
                .buttonStyle(.plain).foregroundStyle(Theme.accent)
            }
            if !selected.isEmpty {
                Divider()
                Button(L("清除")) { m.setValue(nil, row: rowID, prop: current) }
                    .buttonStyle(.plain).foregroundStyle(Theme.ink3).font(.uiCallout)
            }
        }
        .padding(12)
        .frame(width: 230)
    }

    private func choose(name: String, current: NoteProperty) {
        let m = model.notes
        guard let id = m.addOption(dbID, current.id, name: name) else { return }
        let updated = m.schema(of: dbID).first { $0.id == current.id } ?? current
        let row = m.library[rowID]
        let selected = Set(row.flatMap { NoteDatabase.value($0, updated) }.map { $0.list ?? ($0.text.map { [$0] } ?? []) } ?? [])
        if !selected.contains(id) { toggle(id, current: updated, selected: selected) }
        text = ""
    }

    private func toggle(_ id: String, current: NoteProperty, selected: Set<String>) {
        let m = model.notes
        if current.type == .select {
            m.setValue(selected.contains(id) ? nil : .text(id), row: rowID, prop: current)
        } else {
            var list = current.options.map(\.id).filter { selected.contains($0) }
            if let i = list.firstIndex(of: id) { list.remove(at: i) } else { list.append(id) }
            m.setValue(list.isEmpty ? nil : .list(list), row: rowID, prop: current)
        }
    }

    private func recolor(_ option: String, _ color: NoteColor) {
        model.notes.updateDatabase(dbID) { meta in
            meta.schema = NoteDatabase.normalized(meta.schema).map { p in
                guard p.id == prop.id else { return p }
                var q = p
                q.options = q.options.map { var o = $0; if o.id == option { o.color = color }; return o }
                return q
            }
        }
    }
}

private struct DateEditor: View {
    @Environment(AppModel.self) private var model
    let rowID: String
    let prop: NoteProperty
    let value: String?
    @State private var date = Date()
    @State private var withTime = false

    var body: some View {
        let m = model.notes
        VStack(alignment: .leading, spacing: 10) {
            DatePicker("", selection: $date, displayedComponents: withTime ? [.date, .hourAndMinute] : [.date])
                .datePickerStyle(.graphical).labelsHidden()
            Toggle(L("包含时间"), isOn: $withTime).toggleStyle(.checkbox)
            HStack {
                Button(L("今天")) { date = Date() }
                Spacer()
                Button(L("清除")) { m.setValue(nil, row: rowID, prop: prop) }
            }
            .buttonStyle(StudioButtonStyle(kind: .quiet))
        }
        .padding(12)
        .onAppear {
            if let v = value, let d = NoteDatabase.parseDate(v) {
                date = d
                withTime = v.count > 10
            }
        }
        .onChange(of: date) { _, d in m.setValue(.text(NoteDatabase.formatDate(d, withTime: withTime)), row: rowID, prop: prop) }
        .onChange(of: withTime) { _, t in m.setValue(.text(NoteDatabase.formatDate(date, withTime: t)), row: rowID, prop: prop) }
    }
}

// MARK: - 看板

private struct DatabaseBoard: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    let schema: [NoteProperty]
    let view: NoteView
    let rows: [NotePage]

    var body: some View {
        let m = model.notes
        let group = NoteDatabase.groupProperty(view, schema: schema)
        let groups = NoteDatabase.groups(rows, schema: schema, view: view, search: m.databaseSearch[dbID] ?? "")
        let shown = schema.filter { $0.type != .title && $0.id != group?.id && !view.hidden.contains($0.id) }
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(groups) { g in
                    BoardColumn(dbID: dbID, group: g, groupProp: group, shown: shown)
                }
                if group == nil {
                    Text("看板按单选字段分列：先加一个单选字段").font(.uiCaption).foregroundStyle(Theme.ink3).padding(12)
                }
            }
            .padding(.bottom, 10)
        }
    }
}

private struct BoardColumn: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    let group: NoteDatabase.BoardGroup
    let groupProp: NoteProperty?
    let shown: [NoteProperty]
    @State private var targeted = false

    var body: some View {
        let m = model.notes
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let o = group.option { OptionChip(option: o) } else {
                    Text(L("没有\(groupProp?.name ?? "")")).font(.geist(11.5, .medium)).foregroundStyle(Theme.ink3)
                }
                Text(verbatim: "\(group.rows.count)").font(.geistMono(11)).foregroundStyle(Theme.ink3)
                Spacer()
                Button { add(m) } label: { Image(systemName: "plus").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.ink3).help(L("在这一列新建"))
            }
            .padding(.horizontal, 4)
            ForEach(group.rows) { row in
                BoardCard(dbID: dbID, row: row, shown: shown)
                    .draggable(row.id)
            }
            Button { add(m) } label: {
                Label(L("新建"), systemImage: "plus").font(.uiCaption).foregroundStyle(Theme.ink3)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).frame(height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .frame(width: 264, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(targeted ? Theme.accent.opacity(0.10) : (group.option?.color.color ?? Theme.ink3).opacity(0.05)))
        .dropDestination(for: String.self) { ids, _ in
            guard let groupProp else { return false }
            for id in ids { m.setValue(group.option.map { .text($0.id) }, row: id, prop: groupProp) }
            m.flush()
            return true
        } isTargeted: { targeted = $0 }
    }

    private func add(_ m: NotesModel) {
        var values: [String: NoteValue] = [:]
        if let groupProp, let o = group.option { values[groupProp.id] = .text(o.id) }
        m.addRow(dbID, values: values, open: true)
    }
}

private struct BoardCard: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    let row: NotePage
    let shown: [NoteProperty]
    @State private var hover = false

    var body: some View {
        let m = model.notes
        Button { m.open(row.id) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    if let icon = row.meta.icon { Text(verbatim: icon).font(.system(size: 12)) }
                    Text(verbatim: row.displayTitle).font(.uiCallout.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                ForEach(shown) { p in
                    if let v = NoteDatabase.value(row, p), !v.isEmpty {
                        cardValue(v, p)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.overlay(hover ? 0.09 : 0.06)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .contextMenu {
            Button(L("打开")) { m.open(row.id) }
            Button(L("删除这一行"), role: .destructive) { m.trashPage(row.id) }
        }
    }

    @ViewBuilder
    private func cardValue(_ v: NoteValue, _ p: NoteProperty) -> some View {
        switch p.type {
        case .select:
            if let id = v.text, let o = p.option(id) { OptionChip(option: o) }
        case .multiSelect:
            HStack(spacing: 4) { ForEach(v.list ?? [], id: \.self) { id in if let o = p.option(id) { OptionChip(option: o) } } }
        case .checkbox:
            if v.bool == true { Label(p.name, systemImage: "checkmark.square.fill").font(.uiCaption).foregroundStyle(Theme.ink3) }
        default:
            if let s = NoteDatabase.display(v, p) {
                Text(verbatim: s).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(2)
            }
        }
    }
}

// MARK: - 筛选、排序、字段

private struct FilterEditor: View {
    @Environment(AppModel.self) private var model
    let dbID: String

    var body: some View {
        let m = model.notes
        let schema = m.schema(of: dbID)
        let filters = m.currentView(of: dbID).filters
        VStack(alignment: .leading, spacing: 8) {
            if filters.isEmpty { Text("还没有筛选条件").font(.uiCaption).foregroundStyle(Theme.ink3) }
            ForEach(filters) { f in
                let prop = schema.first { $0.id == f.prop }
                HStack(spacing: 6) {
                    Menu(prop?.name ?? L("字段")) {
                        ForEach(schema) { p in
                            Button(p.name) { update(f.id) { $0.prop = p.id; $0.op = NoteDatabase.ops(for: p.type)[0]; $0.value = "" } }
                        }
                    }
                    .fixedSize()
                    Menu(f.op.title) {
                        ForEach(NoteDatabase.ops(for: prop?.type ?? .text), id: \.self) { op in
                            Button(op.title) { update(f.id) { $0.op = op } }
                        }
                    }
                    .fixedSize()
                    if f.op.needsValue {
                        if let prop, prop.type == .select || prop.type == .multiSelect {
                            Menu(prop.option(f.value)?.name ?? L("选一个")) {
                                ForEach(prop.options) { o in Button(o.name) { update(f.id) { $0.value = o.id } } }
                            }
                            .fixedSize()
                        } else {
                            TextField(prop?.type == .date ? "2026-12-31" : L("值"), text: Binding(get: { f.value }, set: { v in update(f.id) { $0.value = v } }))
                                .textFieldStyle(.roundedBorder).frame(width: 130)
                        }
                    }
                    Button { m.updateView(dbID) { $0.filters.removeAll { $0.id == f.id } } } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).foregroundStyle(Theme.ink3)
                }
            }
            Button {
                guard let p = schema.first(where: { $0.type != .title }) ?? schema.first else { return }
                m.updateView(dbID) { $0.filters.append(NoteFilter(prop: p.id, op: NoteDatabase.ops(for: p.type)[0])) }
            } label: { Label(L("加一个条件"), systemImage: "plus").font(.uiCallout) }
                .buttonStyle(.plain).foregroundStyle(Theme.accent)
        }
        .padding(12)
        .frame(minWidth: 320, alignment: .leading)
    }

    private func update(_ id: String, _ change: (inout NoteFilter) -> Void) {
        model.notes.updateView(dbID) { v in
            if let i = v.filters.firstIndex(where: { $0.id == id }) { change(&v.filters[i]) }
        }
    }
}

private struct SortEditor: View {
    @Environment(AppModel.self) private var model
    let dbID: String

    var body: some View {
        let m = model.notes
        let schema = m.schema(of: dbID)
        let sorts = m.currentView(of: dbID).sorts
        VStack(alignment: .leading, spacing: 8) {
            if sorts.isEmpty { Text("按创建的先后排").font(.uiCaption).foregroundStyle(Theme.ink3) }
            ForEach(Array(sorts.enumerated()), id: \.offset) { i, s in
                HStack(spacing: 6) {
                    Menu(schema.first { $0.id == s.prop }?.name ?? L("字段")) {
                        ForEach(schema) { p in Button(p.name) { m.updateView(dbID) { $0.sorts[i].prop = p.id } } }
                    }
                    .fixedSize()
                    Picker("", selection: Binding(get: { s.ascending }, set: { a in m.updateView(dbID) { $0.sorts[i].ascending = a } })) {
                        Text("升序").tag(true)
                        Text("降序").tag(false)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Button { m.updateView(dbID) { $0.sorts.remove(at: i) } } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).foregroundStyle(Theme.ink3)
                }
            }
            Button {
                guard let p = schema.first(where: { p in !sorts.contains { $0.prop == p.id } }) else { return }
                m.updateView(dbID) { $0.sorts.append(NoteSort(prop: p.id)) }
            } label: { Label(L("加一个排序"), systemImage: "plus").font(.uiCallout) }
                .buttonStyle(.plain).foregroundStyle(Theme.accent)
        }
        .padding(12)
        .frame(minWidth: 280, alignment: .leading)
    }
}

private struct FieldsEditor: View {
    @Environment(AppModel.self) private var model
    let dbID: String

    var body: some View {
        let m = model.notes
        let view = m.currentView(of: dbID)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(m.schema(of: dbID)) { p in
                HStack(spacing: 8) {
                    Image(systemName: p.type.symbol).font(.system(size: 11)).foregroundStyle(Theme.ink3).frame(width: 16)
                    Text(verbatim: p.name).font(.uiCallout)
                    Spacer()
                    if p.type != .title {
                        let hidden = view.hidden.contains(p.id)
                        Button {
                            m.updateView(dbID) { v in
                                if hidden { v.hidden.removeAll { $0 == p.id } } else { v.hidden.append(p.id) }
                            }
                        } label: { Image(systemName: hidden ? "eye.slash" : "eye") }
                            .buttonStyle(.plain).foregroundStyle(hidden ? Theme.ink4 : Theme.ink2)
                    }
                }
            }
            Divider()
            Menu {
                ForEach(NotePropertyType.addable, id: \.self) { t in
                    Button { m.addProperty(dbID, type: t) } label: { Label(t.title, systemImage: t.symbol) }
                }
            } label: { Label(L("新建字段"), systemImage: "plus").font(.uiCallout) }
                .menuStyle(.borderlessButton).fixedSize()
        }
        .padding(12)
        .frame(width: 240, alignment: .leading)
    }
}

// MARK: - 行页面顶部的字段

struct RowProperties: View {
    @Environment(AppModel.self) private var model
    let rowID: String
    let dbID: String

    var body: some View {
        let m = model.notes
        VStack(alignment: .leading, spacing: 2) {
            ForEach(m.schema(of: dbID).filter { $0.type != .title }) { p in
                HStack(spacing: 8) {
                    Label(p.name, systemImage: p.type.symbol).font(.uiCallout).foregroundStyle(Theme.ink3)
                        .frame(width: 140, alignment: .leading)
                    PropertyCell(dbID: dbID, rowID: rowID, prop: p, numbersTrailing: false)
                        .frame(maxWidth: 360, alignment: .leading)
                }
                .frame(minHeight: 30)
            }
            Rectangle().fill(Theme.line).frame(height: 1).padding(.top, 8)
        }
    }
}
