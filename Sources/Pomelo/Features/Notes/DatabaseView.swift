import AppKit
import PomeloCore
import SwiftUI

/// 数据库：视图标签、工具栏（搜索、分组、筛选、排序、字段）、表格 / 看板 / 列表 / 画廊 / 日历。
/// 每次渲染先把要显示的行查好（筛选、搜索、排序），公式、汇总、关联的标题都在同一个 NoteDatabaseContext 里算（算过的不再算）
struct DatabaseView: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    @State private var showFilter = false
    @State private var showSort = false
    @State private var showFields = false
    @State private var renamingView: String?
    @State private var viewName = ""
    /// 工具栏有多宽、右边的按钮全显示要多宽（窄了只留图标）
    @State private var barWidth: CGFloat = 0
    @State private var toolsWidth: CGFloat = 0

    var body: some View {
        let m = model.notes
        let schema = m.schema(of: dbID)
        let view = m.currentView(of: dbID)
        let ctx = m.databaseContext()
        let all = m.rows(of: dbID)
        let d = DatabaseLayout(dbID: dbID, schema: schema, view: view,
                               rows: NoteDatabase.query(all, schema: schema, view: view, search: m.databaseSearch[dbID] ?? "", in: ctx),
                               total: all.count, ctx: ctx)
        VStack(alignment: .leading, spacing: 12) {
            toolbar(d)
            switch view.type {
            case .table: DatabaseTable(d: d)
            case .board: DatabaseBoard(d: d)
            case .list: DatabaseList(d: d)
            case .gallery: DatabaseGallery(d: d)
            case .calendar: DatabaseCalendar(d: d)
            }
            if d.rows.count != d.total {
                Text(L("显示 \(d.rows.count) / \(d.total) 行（筛选、搜索隐藏了其余的）")).font(.uiCaption).foregroundStyle(Theme.ink3)
                    .padding(.horizontal, 8)
            }
        }
    }

    /// 视图标签在左、按钮在右；一行放不下时标签单独一行（可以横着滚），按钮放到下一行；再窄按钮只留图标
    private func toolbar(_ d: DatabaseLayout) -> some View {
        let m = model.notes
        let compact = toolsWidth > 0 && barWidth > 0 && barWidth < toolsWidth
        return DatabaseToolbarLayout {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(m.views(of: dbID)) { v in viewTab(v, active: v.id == d.view.id) }
                    Menu {
                        ForEach(NoteViewType.allCases, id: \.self) { t in
                            Button { m.addView(dbID, type: t) } label: { Label(t.title, systemImage: t.symbol) }
                        }
                    } label: {
                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help(L("加一个视图"))
                }
            }
            tools(d, compact: compact)
                .fixedSize()
                // 记下按钮全显示时要多宽（只留图标时不记），窄过它就只留图标
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
                    if !compact { toolsWidth = w }
                }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
    }

    private func tools(_ d: DatabaseLayout, compact: Bool) -> some View {
        let m = model.notes
        return HStack(spacing: compact ? 2 : 4) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 10.5)).foregroundStyle(Theme.ink3)
                TextField(L("搜索"), text: Binding(get: { m.databaseSearch[dbID] ?? "" }, set: { m.databaseSearch[dbID] = $0 }))
                    .textFieldStyle(.plain).font(.uiCallout).frame(width: compact ? 64 : 110)
            }
            .padding(.horizontal, 8).frame(height: 26)
            .background(Theme.overlay(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .padding(.trailing, compact ? 2 : 0)
            if d.view.type.canGroup || d.view.type == .board { groupMenu(d, compact: compact) }
            if d.view.type == .calendar { calendarMenu(d, compact: compact) }
            toolbarButton(L("筛选"), "line.3.horizontal.decrease", count: d.view.filters.count, compact: compact) { showFilter = true }
                .popover(isPresented: $showFilter, arrowEdge: .bottom) { FilterEditor(dbID: dbID) }
            toolbarButton(L("排序"), "arrow.up.arrow.down", count: d.view.sorts.count, compact: compact) { showSort = true }
                .popover(isPresented: $showSort, arrowEdge: .bottom) { SortEditor(dbID: dbID) }
            toolbarButton(L("字段"), "slider.horizontal.3", count: d.view.hidden.count, compact: compact) { showFields = true }
                .popover(isPresented: $showFields, arrowEdge: .bottom) { FieldsEditor(dbID: dbID) }
            Button { m.addRow(dbID) } label: { Label(L("新建"), systemImage: "plus") }
                .buttonStyle(StudioButtonStyle(kind: .primary))
                .padding(.leading, compact ? 2 : 0)
        }
    }

    /// 分组（表格、列表、画廊；可以不分）/ 分列（看板）按哪个字段
    private func groupMenu(_ d: DatabaseLayout, compact: Bool) -> some View {
        let m = model.notes
        let board = d.view.type == .board
        let current = NoteDatabase.groupProperty(d.view, schema: d.schema)
        let choices = d.schema.filter { NoteDatabase.canGroup(by: $0.type, board: board) }
        return Menu {
            Picker(board ? L("按哪个字段分列") : L("按哪个字段分组"), selection: Binding(get: { current?.id ?? "" }, set: { id in
                m.updateView(dbID) { $0.groupBy = id.isEmpty ? nil : id }
            })) {
                if !board { Text(L("不分组")).tag("") }
                ForEach(choices) { p in Label(p.name, systemImage: p.type.symbol).tag(p.id) }
            }
            .pickerStyle(.inline)
        } label: {
            toolbarLabel(board ? L("分列") : L("分组"), "square.stack.3d.down.right", detail: current?.name, compact: compact)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(board ? L("分列") : L("分组"))
    }

    /// 日历按哪个日期字段排
    private func calendarMenu(_ d: DatabaseLayout, compact: Bool) -> some View {
        let m = model.notes
        let current = NoteDatabase.calendarProperty(d.view, schema: d.schema)
        let choices = d.schema.filter { NoteDatabase.canCalendar($0.type) }
        return Menu {
            Picker(L("按哪个日期排"), selection: Binding(get: { current?.id ?? "" }, set: { id in
                m.updateView(dbID) { $0.calendarBy = id.isEmpty ? nil : id }
            })) {
                ForEach(choices) { p in Label(p.name, systemImage: p.type.symbol).tag(p.id) }
            }
            .pickerStyle(.inline)
        } label: {
            toolbarLabel(L("日期"), "calendar", detail: current?.name, compact: compact)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(L("日历按哪个日期排"))
    }

    private func viewTab(_ v: NoteView, active: Bool) -> some View {
        let m = model.notes
        return Button { m.activeView[dbID] = v.id } label: {
            HStack(spacing: 5) {
                Image(systemName: v.type.symbol).font(.system(size: 10.5))
                Text(verbatim: v.name).font(.uiCallout.weight(active ? .semibold : .regular)).lineLimit(1)
            }
            .foregroundStyle(active ? Theme.ink : Theme.ink3)
            .padding(.horizontal, 10).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(active ? Theme.overlay(0.08) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(L("重命名")) { viewName = v.name; renamingView = v.id }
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

    /// compact：窄的时候不写按钮名（鼠标放上去有提示），只留图标和选了什么、几个
    private func toolbarLabel(_ title: String, _ symbol: String, detail: String? = nil, count: Int = 0, compact: Bool = false) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10.5))
            if !compact { Text(verbatim: title).font(.uiCallout) }
            if let detail { Text(verbatim: detail).font(.uiCallout).foregroundStyle(Theme.accent).lineLimit(1) }
            if count > 0 { Text(verbatim: "\(count)").font(.geistMono(10.5)).foregroundStyle(Theme.accent) }
        }
        .foregroundStyle(count > 0 || detail != nil ? Theme.ink : Theme.ink3)
        .padding(.horizontal, compact ? 6 : 8).frame(height: 26)
        .contentShape(Rectangle())
    }

    private func toolbarButton(_ title: String, _ symbol: String, count: Int, compact: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { toolbarLabel(title, symbol, count: count, compact: compact) }
            .buttonStyle(.plain)
            .help(title)
    }
}

/// 数据库的工具栏：视图标签在左、按钮在右；一行放不下时标签单独一行（宽度给满，多了可以横着滚），按钮放到下一行的右边
private struct DatabaseToolbarLayout: Layout {
    var spacing: CGFloat = 12
    var rowSpacing: CGFloat = 8
    /// 一行里至少给视图标签留这么宽（标签少时按标签实际的宽）
    var minTabs: CGFloat = 240

    private func oneRow(_ width: CGFloat, _ tabs: CGSize, _ tools: CGSize) -> Bool {
        width >= min(tabs.width, minTabs) + spacing + tools.width
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let tabs = subviews[0].sizeThatFits(.unspecified), tools = subviews[1].sizeThatFits(.unspecified)
        let width = proposal.width ?? tabs.width + spacing + tools.width
        if oneRow(width, tabs, tools) { return CGSize(width: width, height: max(tabs.height, tools.height)) }
        return CGSize(width: width, height: tabs.height + rowSpacing + tools.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let tabs = subviews[0].sizeThatFits(.unspecified), tools = subviews[1].sizeThatFits(.unspecified)
        if oneRow(bounds.width, tabs, tools) {
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                              proposal: ProposedViewSize(width: max(0, bounds.width - tools.width - spacing), height: tabs.height))
            subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(tools))
        } else {
            subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: tabs.height))
            subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.minY + tabs.height + rowSpacing), anchor: .topTrailing,
                              proposal: ProposedViewSize(tools))
        }
    }
}

/// 一个视图这一次渲染要用的：字段、视图的设置、查好的行（筛选、搜索、排序过的）、算公式的 context
struct DatabaseLayout {
    let dbID: String
    let schema: [NoteProperty]
    let view: NoteView
    let rows: [NotePage]
    /// 数据库一共几行（没筛选的）
    let total: Int
    let ctx: NoteDatabaseContext

    /// 行很多时每组先显示这么多（再点“再显示”）
    static let pageSize = 100

    /// 表格的列：标题总是显示，别的看这个视图藏没藏
    var props: [NoteProperty] { schema.filter { $0.type == .title || !view.hidden.contains($0.id) } }

    /// 卡片、列表行上显示的字段（不含标题，也不含 except：看板分列的那个字段）
    func shown(except: String? = nil) -> [NoteProperty] {
        schema.filter { $0.type != .title && $0.id != except && !view.hidden.contains($0.id) }
    }

    /// 组的 key（收起来、显示几行按它记）
    func key(_ group: String) -> String { view.id + "/" + group }

    /// 在某一组里新建：这一行在分组字段上的值
    func values(for group: NoteDatabase.BoardGroup, by prop: NoteProperty) -> [String: NoteValue] {
        NoteDatabase.valueForGroup(group.option, prop: prop, current: nil).map { [prop.id: $0] } ?? [:]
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

/// 选项的小标签（状态的前面带一个圆点）
struct OptionChip: View {
    let option: NoteSelectOption
    var status = false

    var body: some View {
        HStack(spacing: 4) {
            if status { Circle().fill(option.color.color).frame(width: 6, height: 6) }
            Text(verbatim: option.name).font(.geist(11.5, .medium)).lineLimit(1)
        }
        .foregroundStyle(option.color.color)
        .padding(.horizontal, 7).frame(height: 20)
        .background(option.color.color.opacity(0.16), in: RoundedRectangle(cornerRadius: status ? 10 : 5, style: .continuous))
    }
}

/// 字段类型的菜单项：常用的在上面，自动算的、关联这些在下面
struct PropertyTypeItems: View {
    let pick: (NotePropertyType) -> Void

    static let advanced: Set<NotePropertyType> = [.relation, .rollup, .formula, .createdTime, .editedTime, .uniqueID]

    var body: some View {
        ForEach(NotePropertyType.addable.filter { !Self.advanced.contains($0) }, id: \.self) { t in
            Button { pick(t) } label: { Label(t.title, systemImage: t.symbol) }
        }
        Divider()
        ForEach(NotePropertyType.addable.filter { Self.advanced.contains($0) }, id: \.self) { t in
            Button { pick(t) } label: { Label(t.title, systemImage: t.symbol) }
        }
    }
}

// MARK: - 表格

private struct DatabaseTable: View {
    @Environment(AppModel.self) private var model
    let d: DatabaseLayout

    static func width(_ p: NoteProperty) -> CGFloat {
        switch p.type {
        case .title: return 280
        case .checkbox: return 84
        case .number, .uniqueID: return 110
        case .date, .createdTime, .editedTime: return 150
        case .multiSelect, .relation: return 220
        case .select, .status, .formula, .rollup: return 160
        default: return 180
        }
    }

    var body: some View {
        let m = model.notes
        let props = d.props
        let group = NoteDatabase.groupProperty(d.view, schema: d.schema)
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(props) { p in
                        HeaderCell(dbID: d.dbID, prop: p).frame(width: Self.width(p), alignment: .leading)
                    }
                    Menu {
                        PropertyTypeItems { m.addProperty(d.dbID, type: $0) }
                    } label: {
                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).frame(width: 34, height: 30)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help(L("加一个字段"))
                }
                Rectangle().fill(Theme.line).frame(height: 1)
                if let group {
                    ForEach(NoteDatabase.grouped(d.rows, by: group)) { g in
                        let key = d.key(g.id)
                        let collapsed = m.collapsedGroups.contains(key)
                        GroupHeader(option: g.option, prop: group, count: g.rows.count, collapsed: collapsed) {
                            if collapsed { m.collapsedGroups.remove(key) } else { m.collapsedGroups.insert(key) }
                        }
                        .padding(.top, 10)
                        if !collapsed {
                            Rectangle().fill(Theme.line).frame(height: 1)
                            TableRows(d: d, rows: g.rows, props: props, key: key)
                            NewRowButton { m.addRow(d.dbID, values: d.values(for: g, by: group)) }
                        }
                    }
                } else {
                    TableRows(d: d, rows: d.rows, props: props, key: d.key(""))
                    NewRowButton { m.addRow(d.dbID) }
                }
                Rectangle().fill(Theme.line).frame(height: 1)
                HStack(spacing: 0) {
                    ForEach(props) { p in
                        CalculationCell(d: d, prop: p).frame(width: Self.width(p))
                    }
                }
            }
            .padding(.bottom, 8)
        }
    }
}

/// 表格里的一批行：行多时先显示一部分
private struct TableRows: View {
    @Environment(AppModel.self) private var model
    let d: DatabaseLayout
    let rows: [NotePage]
    let props: [NoteProperty]
    let key: String

    var body: some View {
        let m = model.notes
        let limit = m.rowLimits[key] ?? DatabaseLayout.pageSize
        ForEach(rows.prefix(limit)) { row in
            TableRowView(d: d, row: row, props: props)
            Rectangle().fill(Theme.line).frame(height: 1)
        }
        if rows.count > limit {
            MoreRowsButton(remaining: rows.count - limit) { m.rowLimits[key] = limit + DatabaseLayout.pageSize }
        }
    }
}

/// “再显示 100 行”
struct MoreRowsButton: View {
    let remaining: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(L("再显示 \(min(remaining, DatabaseLayout.pageSize)) 行（还有 \(remaining) 行）"), systemImage: "arrow.down")
                .font(.uiCaption).foregroundStyle(Theme.ink3)
                .padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 一组下面的“新建”
struct NewRowButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(L("新建"), systemImage: "plus").font(.uiCallout).foregroundStyle(Theme.ink3)
                .padding(.horizontal, 8).frame(height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct HeaderCell: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    let prop: NoteProperty
    @State private var renaming = false
    @State private var name = ""
    @State private var configuring = false

    var body: some View {
        let m = model.notes
        Menu {
            Button(L("重命名")) { name = prop.name; renaming = true }
            if prop.type != .title {
                Menu(L("类型")) {
                    PropertyTypeItems { m.changeType(dbID, prop.id, to: $0) }
                }
            }
            if PropertyConfigView.hasConfig(prop.type) {
                Button(PropertyConfigView.title(prop.type)) { configuring = true }
            }
            if prop.type == .number || prop.type == .formula || prop.type == .rollup {
                Menu(L("数字格式")) {
                    Picker(L("数字格式"), selection: Binding(get: { prop.format ?? .plain }, set: { f in
                        m.updateProperty(dbID, prop.id) { $0.format = f == .plain ? nil : f }
                    })) {
                        ForEach(NoteNumberFormat.allCases, id: \.self) { f in Text(verbatim: f.title).tag(f) }
                    }
                    .pickerStyle(.inline)
                }
            }
            Divider()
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
        .background {
            Color.clear.popover(isPresented: $configuring, arrowEdge: .bottom) { PropertyConfigView(dbID: dbID, propID: prop.id) }
        }
        // 刚加的关联、汇总、公式：马上打开设置
        .onAppear { openPendingConfig(m) }
        .onChange(of: m.pendingConfig) { _, _ in openPendingConfig(m) }
    }

    private func openPendingConfig(_ m: NotesModel) {
        guard m.pendingConfig == prop.id else { return }
        m.pendingConfig = nil
        configuring = true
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
    let d: DatabaseLayout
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
                            PropertyCell(dbID: d.dbID, row: row, prop: p, ctx: d.ctx)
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
                        PropertyCell(dbID: d.dbID, row: row, prop: p, ctx: d.ctx)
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

// MARK: - 单元格（表格、行页面顶部共用）

struct PropertyCell: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    let row: NotePage
    let prop: NoteProperty
    let ctx: NoteDatabaseContext
    var compact = false
    /// 数字靠右（表格里）；行页面顶部的字段区里靠左
    var numbersTrailing = true

    var body: some View {
        let m = model.notes
        let value = NoteDatabase.stored(row, prop)
        switch prop.type {
        case .title, .text, .url, .email, .phone:
            TextField(prop.type == .title ? L("无标题") : "", text: Binding(
                get: { value?.text ?? "" },
                set: { new in m.setValue(new.isEmpty && prop.type != .title ? nil : .text(new), row: row.id, prop: prop) }))
                .textFieldStyle(.plain)
                .font(prop.type == .title ? .uiCallout.weight(.medium) : .uiCallout)
                .padding(.horizontal, 8)
                .overlay(alignment: .trailing) { linkButton(value) }
        case .number:
            NumberField(value: value.flatMap { $0.number ?? $0.text.flatMap(Double.init) }, format: prop.format ?? .plain,
                        trailing: numbersTrailing) { n in
                m.setValue(n.map { .number($0) }, row: row.id, prop: prop)
            }
        case .checkbox:
            Toggle("", isOn: Binding(get: { value.map(NoteDatabase.isChecked) ?? false }, set: { m.setValue(.bool($0), row: row.id, prop: prop) }))
                .toggleStyle(.checkbox).labelsHidden().padding(.horizontal, 8)
        case .select, .multiSelect, .status:
            OptionCell(dbID: dbID, row: row, prop: prop, value: value, compact: compact)
        case .date:
            DateCell(row: row, prop: prop, value: value, compact: compact)
        case .relation:
            RelationCell(dbID: dbID, row: row, prop: prop, ctx: ctx, compact: compact)
        case .formula, .rollup:
            ComputedValue(value: ctx.computed(row, prop), prop: prop, calendar: ctx.calendar, trailing: numbersTrailing)
                .padding(.horizontal, 8).frame(minHeight: 28)
        case .createdTime, .editedTime, .uniqueID:
            Text(verbatim: NoteDatabase.display(row, prop, in: ctx) ?? "")
                .font(.uiCallout).monospacedDigit().foregroundStyle(Theme.ink3).lineLimit(1)
                .padding(.horizontal, 8).frame(minHeight: 28)
                .frame(maxWidth: .infinity, alignment: prop.type == .uniqueID && numbersTrailing ? .trailing : .leading)
                .help(L("自动生成的，不能改"))
        }
    }

    /// 网址、邮箱、电话：点一下打开（浏览器、邮件、电话 App）
    @ViewBuilder
    private func linkButton(_ value: NoteValue?) -> some View {
        if let s = value?.text, let url = Self.link(prop.type, s) {
            Button { NSWorkspace.shared.open(url) } label: {
                Image(systemName: prop.type == .email ? "envelope" : prop.type == .phone ? "phone" : "arrow.up.right.square")
            }
            .buttonStyle(.plain).foregroundStyle(Theme.accent).padding(.trailing, 6)
        }
    }

    static func link(_ type: NotePropertyType, _ s: String) -> URL? {
        let t = s.trimmingCharacters(in: .whitespaces)
        switch type {
        case .url:
            guard let u = URL(string: t), u.scheme?.hasPrefix("http") == true else { return nil }
            return u
        case .email:
            guard t.contains("@"), !t.contains(where: \.isWhitespace) else { return nil }
            return URL(string: "mailto:" + (t.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed.union(["@"])) ?? t))
        case .phone:
            let digits = t.filter { $0.isASCII && ($0.isNumber || $0 == "+") }
            return digits.isEmpty ? nil : URL(string: "tel:" + digits)
        default:
            return nil
        }
    }
}

/// 数字：没在编辑时按字段的格式显示（1,234.5、¥12.00、50%），点进去编辑原来的数，回车或者点开别处时存
private struct NumberField: View {
    let value: Double?
    let format: NoteNumberFormat
    let trailing: Bool
    let commit: (Double?) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $draft)
            .textFieldStyle(.plain).font(.uiCallout).monospacedDigit()
            .multilineTextAlignment(trailing ? .trailing : .leading)
            .padding(.horizontal, 8)
            .focused($focused)
            .onAppear { draft = shown }
            .onChange(of: focused) { _, on in
                if on {
                    draft = editing
                } else {
                    save()
                    draft = shown
                }
            }
            .onChange(of: value) { _, _ in if !focused { draft = shown } }
            .onChange(of: format) { _, _ in if !focused { draft = shown } }
            .onSubmit { save() }
    }

    private var shown: String { value.map { NoteDatabase.formatNumber($0, as: format) } ?? "" }

    /// 编辑时的写法：百分比写成 12.5%，别的写原来的数
    private var editing: String {
        guard let value else { return "" }
        return format == .percent ? NoteDatabase.formatNumber(value, as: .percent) : NoteDatabase.formatNumber(value)
    }

    private func save() {
        let t = draft.trimmingCharacters(in: .whitespaces)
        if t.isEmpty {
            if value != nil { commit(nil) }
            return
        }
        // 百分比字段里写 12 就是 12%
        let n = NoteDatabase.parseNumber(format == .percent && !t.hasSuffix("%") ? t + "%" : t)
        if let n, n != value { commit(n) }
    }
}

/// 单选、多选、状态：选项的小标签，点开选
private struct OptionCell: View {
    let dbID: String
    let row: NotePage
    let prop: NoteProperty
    let value: NoteValue?
    var compact = false
    @State private var editing = false

    var body: some View {
        let ids = prop.type == .multiSelect ? (value?.list ?? []) : (value?.text.map { [$0] } ?? [])
        Button { editing = true } label: {
            // 选项不挤扁：放不下的在格子边上截掉（和 Notion 一样）
            HStack(spacing: 4) {
                ForEach(ids, id: \.self) { id in
                    if let o = prop.option(id) { OptionChip(option: o, status: prop.type == .status).fixedSize() }
                }
                if ids.isEmpty { Text(verbatim: compact ? "" : "—").foregroundStyle(Theme.ink4) }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).clipped()
            .padding(.horizontal, 8).frame(minHeight: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $editing, arrowEdge: .bottom) { OptionPicker(dbID: dbID, rowID: row.id, prop: prop) }
    }
}

private struct DateCell: View {
    let row: NotePage
    let prop: NoteProperty
    let value: NoteValue?
    var compact = false
    @State private var show = false

    var body: some View {
        Button { show = true } label: {
            Text(verbatim: value.flatMap { NoteDatabase.display($0, prop) } ?? (compact ? "" : "—"))
                .font(.uiCallout).monospacedDigit()
                .foregroundStyle(value == nil ? Theme.ink4 : Theme.ink)
                .padding(.horizontal, 8).frame(minHeight: 28, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $show, arrowEdge: .bottom) { DateEditor(rowID: row.id, prop: prop, value: value?.text) }
    }
}

/// 关联：连着的行的标题（点一下打开那一行），点空白处选
private struct RelationCell: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    let row: NotePage
    let prop: NoteProperty
    let ctx: NoteDatabaseContext
    var compact = false
    @State private var picking = false

    /// 一个格子里最多画几个
    static let limit = 20

    var body: some View {
        let m = model.notes
        let related = ctx.related(row, prop)
        // 连了很多行时只画前面一些（格子里本来也只看得到几个），放不下的在格子边上截掉
        HStack(spacing: 4) {
            ForEach(related.prefix(Self.limit)) { r in
                Button { m.open(r.id) } label: { RelationChip(page: r).fixedSize() }
                    .buttonStyle(.plain)
                    .help(L("打开“\(r.displayTitle)”"))
            }
            if related.count > Self.limit {
                Text(verbatim: "+\(related.count - Self.limit)").font(.geistMono(11)).foregroundStyle(Theme.ink3).fixedSize()
            }
            if related.isEmpty { Text(verbatim: compact ? "" : "—").foregroundStyle(Theme.ink4) }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).clipped()
        .padding(.horizontal, 8).frame(minHeight: 28)
        .contentShape(Rectangle())
        .onTapGesture { picking = true }
        .popover(isPresented: $picking, arrowEdge: .bottom) { RelationPicker(dbID: dbID, rowID: row.id, propID: prop.id) }
    }
}

/// 关联到的一行：图标 + 标题
struct RelationChip: View {
    let page: NotePage

    var body: some View {
        HStack(spacing: 3) {
            if let icon = page.meta.icon, !icon.isEmpty {
                Text(verbatim: icon).font(.system(size: 10.5))
            } else {
                Image(systemName: "arrow.up.right").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(Theme.ink3)
            }
            Text(verbatim: page.displayTitle).font(.geist(11.5, .medium)).lineLimit(1)
        }
        .foregroundStyle(Theme.ink2)
        .padding(.horizontal, 6).frame(height: 20)
        .background(Theme.overlay(0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// 公式、汇总算出来的：出错的灰着写原因，真假值画成勾选框，数字靠右
struct ComputedValue: View {
    let value: NoteFormula.Value
    let prop: NoteProperty
    let calendar: Calendar
    var trailing = true

    var body: some View {
        switch value {
        case .error(let message):
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 9.5))
                Text(verbatim: message).lineLimit(1)
            }
            .font(.uiCaption).foregroundStyle(Theme.ink4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(message)
        case .bool(let b):
            Image(systemName: b ? "checkmark.square.fill" : "square")
                .font(.system(size: 13)).foregroundStyle(b ? Theme.accent : Theme.ink4)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .number:
            Text(verbatim: NoteDatabase.displayComputed(value, prop, calendar: calendar) ?? "")
                .font(.uiCallout).monospacedDigit().foregroundStyle(Theme.ink2).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
        default:
            Text(verbatim: NoteDatabase.displayComputed(value, prop, calendar: calendar) ?? "")
                .font(.uiCallout).foregroundStyle(Theme.ink2).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 选单选 / 多选 / 状态的选项：可以搜、回车新建；状态按组列
private struct OptionPicker: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    let rowID: String
    let prop: NoteProperty
    @State private var text = ""

    var body: some View {
        let m = model.notes
        let current = m.schema(of: dbID).first { $0.id == prop.id } ?? prop
        let selected = selectedIDs(current)
        let matching = current.options.filter { text.isEmpty || $0.name.localizedCaseInsensitiveContains(text) }
        VStack(alignment: .leading, spacing: 8) {
            TextField(L("搜索或新建选项"), text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit { choose(name: text, current: current) }
            if current.type == .status {
                ForEach(NoteStatusGroup.allCases, id: \.self) { g in
                    let options = matching.filter { $0.statusGroup == g }
                    if !options.isEmpty {
                        Text(verbatim: g.title).font(.uiCaption2).foregroundStyle(Theme.ink3).padding(.top, 2)
                        ForEach(options) { o in optionRow(o, current: current, selected: selected) }
                    }
                }
            } else {
                ForEach(matching) { o in optionRow(o, current: current, selected: selected) }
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

    private func optionRow(_ o: NoteSelectOption, current: NoteProperty, selected: Set<String>) -> some View {
        let m = model.notes
        return Button { toggle(o.id, current: current, selected: selected) } label: {
            HStack {
                OptionChip(option: o, status: current.type == .status)
                Spacer()
                if selected.contains(o.id) { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            ForEach(NoteColor.allCases, id: \.self) { c in
                Button(c.title) { m.updateOption(dbID, current.id, o.id) { $0.color = c } }
            }
            if current.type == .status {
                Divider()
                ForEach(NoteStatusGroup.allCases.filter { $0 != o.statusGroup }, id: \.self) { g in
                    Button(L("移到“\(g.title)”")) { m.updateOption(dbID, current.id, o.id) { $0.group = g } }
                }
            }
        }
    }

    private func selectedIDs(_ current: NoteProperty) -> Set<String> {
        let v = model.notes.library[rowID].flatMap { NoteDatabase.stored($0, current) }
        return Set(v?.list ?? v?.text.map { [$0] } ?? [])
    }

    private func choose(name: String, current: NoteProperty) {
        let m = model.notes
        guard let id = m.addOption(dbID, current.id, name: name) else { return }
        let updated = m.schema(of: dbID).first { $0.id == current.id } ?? current
        let selected = selectedIDs(updated)
        if !selected.contains(id) { toggle(id, current: updated, selected: selected) }
        text = ""
    }

    private func toggle(_ id: String, current: NoteProperty, selected: Set<String>) {
        let m = model.notes
        if current.type == .multiSelect {
            var list = current.options.map(\.id).filter { selected.contains($0) }
            if let i = list.firstIndex(of: id) { list.remove(at: i) } else { list.append(id) }
            m.setValue(list.isEmpty ? nil : .list(list), row: rowID, prop: current)
        } else {
            m.setValue(selected.contains(id) ? nil : .text(id), row: rowID, prop: current)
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
    let d: DatabaseLayout

    var body: some View {
        let group = NoteDatabase.groupProperty(d.view, schema: d.schema)
        let groups = group.map { NoteDatabase.grouped(d.rows, by: $0) } ?? [NoteDatabase.BoardGroup(option: nil, rows: d.rows)]
        let shown = d.shown(except: group?.id)
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(groups) { g in
                    BoardColumn(d: d, group: g, groupProp: group, shown: shown)
                }
                if group == nil {
                    Text("看板按单选或状态字段分列：先加一个单选或状态字段").font(.uiCaption).foregroundStyle(Theme.ink3).padding(12)
                }
            }
            .padding(.bottom, 10)
        }
    }
}

private struct BoardColumn: View {
    @Environment(AppModel.self) private var model
    let d: DatabaseLayout
    let group: NoteDatabase.BoardGroup
    let groupProp: NoteProperty?
    let shown: [NoteProperty]
    @State private var targeted = false

    var body: some View {
        let m = model.notes
        let key = d.key(group.id)
        let limit = m.rowLimits[key] ?? DatabaseLayout.pageSize
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                GroupLabel(option: group.option, prop: groupProp)
                Text(verbatim: "\(group.rows.count)").font(.geistMono(11)).foregroundStyle(Theme.ink3)
                Spacer()
                Button { add(m) } label: { Image(systemName: "plus").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.ink3).help(L("在这一列新建"))
            }
            .padding(.horizontal, 4)
            ForEach(group.rows.prefix(limit)) { row in
                BoardCard(d: d, row: row, shown: shown)
                    .draggable(row.id)
            }
            if group.rows.count > limit {
                MoreRowsButton(remaining: group.rows.count - limit) { m.rowLimits[key] = limit + DatabaseLayout.pageSize }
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
            for id in ids {
                let current = m.library[id].flatMap { NoteDatabase.stored($0, groupProp) }
                m.setValue(NoteDatabase.valueForGroup(group.option, prop: groupProp, current: current), row: id, prop: groupProp)
            }
            m.flush()
            return true
        } isTargeted: { targeted = $0 }
    }

    private func add(_ m: NotesModel) {
        m.addRow(d.dbID, values: groupProp.map { d.values(for: group, by: $0) } ?? [:], open: true)
    }
}

private struct BoardCard: View {
    @Environment(AppModel.self) private var model
    let d: DatabaseLayout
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
                ForEach(shown.filter { RowBadge.hasValue(row, $0, d.ctx) }) { p in
                    RowBadge(row: row, prop: p, ctx: d.ctx, showName: true)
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
                            Button(p.name) { update(f.id) { $0.prop = p.id; $0.op = NoteDatabase.ops(for: p)[0]; $0.value = "" } }
                        }
                    }
                    .fixedSize()
                    Menu(f.op.title) {
                        ForEach(prop.map { NoteDatabase.ops(for: $0) } ?? NoteDatabase.ops(for: .text), id: \.self) { op in
                            Button(op.title) { update(f.id) { $0.op = op } }
                        }
                    }
                    .fixedSize()
                    if f.op.needsValue { valueField(f, prop) }
                    Button { m.updateView(dbID) { $0.filters.removeAll { $0.id == f.id } } } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).foregroundStyle(Theme.ink3)
                }
            }
            Button {
                guard let p = schema.first(where: { $0.type != .title }) ?? schema.first else { return }
                m.updateView(dbID) { $0.filters.append(NoteFilter(prop: p.id, op: NoteDatabase.ops(for: p)[0])) }
            } label: { Label(L("加一个条件"), systemImage: "plus").font(.uiCallout) }
                .buttonStyle(.plain).foregroundStyle(Theme.accent)
        }
        .padding(12)
        .frame(minWidth: 320, alignment: .leading)
    }

    @ViewBuilder
    private func valueField(_ f: NoteFilter, _ prop: NoteProperty?) -> some View {
        if let prop, prop.type.hasOptions {
            let options = prop.type == .status ? NoteDatabase.statusOrdered(prop.options) : prop.options
            Menu(prop.option(f.value)?.name ?? L("选一个")) {
                ForEach(options) { o in Button(o.name) { update(f.id) { $0.value = o.id } } }
            }
            .fixedSize()
        } else {
            TextField(prompt(prop), text: Binding(get: { f.value }, set: { v in update(f.id) { $0.value = v } }))
                .textFieldStyle(.roundedBorder).frame(width: 130)
        }
    }

    private func prompt(_ prop: NoteProperty?) -> String {
        guard let prop else { return L("值") }
        if prop.type.isDateLike || (prop.type == .rollup && prop.rollup?.function.isDate == true) { return "2026-12-31" }
        if prop.type == .relation { return L("标题里的字") }
        return L("值")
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

/// 字段：显示 / 隐藏、设置（关联、汇总、公式、编号），新建字段
private struct FieldsEditor: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    /// 正在设置的字段（在这个弹出框里换成它的设置）
    @State private var configuring: String?

    var body: some View {
        let m = model.notes
        if let id = configuring {
            VStack(alignment: .leading, spacing: 0) {
                Button { configuring = nil } label: { Label(L("返回"), systemImage: "chevron.left").font(.uiCallout) }
                    .buttonStyle(.plain).foregroundStyle(Theme.ink3)
                    .padding([.top, .horizontal], 12)
                PropertyConfigView(dbID: dbID, propID: id)
            }
        } else {
            let view = m.currentView(of: dbID)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(m.schema(of: dbID)) { p in
                    HStack(spacing: 8) {
                        Image(systemName: p.type.symbol).font(.system(size: 11)).foregroundStyle(Theme.ink3).frame(width: 16)
                        Text(verbatim: p.name).font(.uiCallout).lineLimit(1)
                        Spacer()
                        if PropertyConfigView.hasConfig(p.type) {
                            Button { configuring = p.id } label: { Image(systemName: "gearshape") }
                                .buttonStyle(.plain).foregroundStyle(Theme.ink3)
                                .help(PropertyConfigView.title(p.type))
                        }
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
                    PropertyTypeItems { t in
                        let id = m.addProperty(dbID, type: t)
                        // 关联、汇总、公式：就在这里接着设置
                        if m.pendingConfig == id {
                            m.pendingConfig = nil
                            configuring = id
                        }
                    }
                } label: { Label(L("新建字段"), systemImage: "plus").font(.uiCallout) }
                    .menuStyle(.borderlessButton).fixedSize()
            }
            .padding(12)
            .frame(width: 240, alignment: .leading)
        }
    }
}

// MARK: - 行页面顶部的字段

struct RowProperties: View {
    @Environment(AppModel.self) private var model
    let rowID: String
    let dbID: String

    var body: some View {
        let m = model.notes
        let ctx = m.databaseContext()
        let row = m.editing?.id == rowID ? m.editing : m.library[rowID]
        VStack(alignment: .leading, spacing: 2) {
            if let row {
                ForEach(m.schema(of: dbID).filter { $0.type != .title }) { p in
                    HStack(spacing: 8) {
                        Label(p.name, systemImage: p.type.symbol).font(.uiCallout).foregroundStyle(Theme.ink3)
                            .frame(width: 140, alignment: .leading)
                        PropertyCell(dbID: dbID, row: row, prop: p, ctx: ctx, numbersTrailing: false)
                            .frame(maxWidth: 360, alignment: .leading)
                    }
                    .frame(minHeight: 30)
                }
            }
            Rectangle().fill(Theme.line).frame(height: 1).padding(.top, 8)
        }
    }
}
