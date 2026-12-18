import AppKit
import PomeloCore
import SwiftUI

// 数据库字段的设置（关联到哪个数据库、汇总怎么算、公式、编号前缀）、关联的选择框、表格底部的计算

// MARK: - 字段的设置

struct PropertyConfigView: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    let propID: String

    /// 有设置的字段类型
    static func hasConfig(_ type: NotePropertyType) -> Bool {
        type == .relation || type == .rollup || type == .formula || type == .uniqueID
    }

    /// 菜单里的那一项
    static func title(_ type: NotePropertyType) -> String {
        switch type {
        case .relation: return L("关联到哪个数据库…")
        case .rollup: return L("汇总怎么算…")
        case .formula: return L("编辑公式…")
        default: return L("编号前缀…")
        }
    }

    var body: some View {
        let m = model.notes
        if let prop = m.schema(of: dbID).first(where: { $0.id == propID }) {
            switch prop.type {
            case .relation: RelationConfig(dbID: dbID, prop: prop)
            case .rollup: RollupConfig(dbID: dbID, prop: prop)
            case .formula: FormulaEditor(dbID: dbID, prop: prop)
            case .uniqueID: PrefixEditor(dbID: dbID, prop: prop)
            default: EmptyView()
            }
        }
    }
}

/// 列很多时才滚动（弹出框里的 ScrollView 不好算高度：少的时候直接排）
private struct ScrollIfLong<Content: View>: View {
    let count: Int
    var limit = 8
    var height: CGFloat = 240
    @ViewBuilder let content: () -> Content

    var body: some View {
        if count > limit {
            ScrollView { VStack(alignment: .leading, spacing: 2) { content() } }.frame(height: height)
        } else {
            VStack(alignment: .leading, spacing: 2) { content() }
        }
    }
}

private struct RelationConfig: View {
    let dbID: String
    let prop: NoteProperty

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("“\(prop.name)”关联到")).font(.uiCaption).foregroundStyle(Theme.ink3)
            DatabaseChoiceList(dbID: dbID, propID: prop.id)
            Text(L("只在这个数据库里显示（单向）。换一个数据库会清掉已经连上的行。"))
                .font(.uiCaption2).foregroundStyle(Theme.ink4).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(width: 270, alignment: .leading)
    }
}

/// 选关联到哪个数据库
struct DatabaseChoiceList: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    let propID: String

    var body: some View {
        let m = model.notes
        let current = m.schema(of: dbID).first { $0.id == propID }?.target
        let dbs = m.databases
        ScrollIfLong(count: dbs.count) {
            ForEach(dbs) { db in
                Button { m.setRelationTarget(dbID, propID, to: db.id) } label: {
                    HStack(spacing: 6) {
                        if let icon = db.meta.icon, !icon.isEmpty {
                            Text(verbatim: icon)
                        } else {
                            Image(systemName: "tablecells").foregroundStyle(Theme.ink3)
                        }
                        Text(verbatim: db.id == dbID ? L("\(db.displayTitle)（这个数据库自己）") : db.displayTitle).lineLimit(1)
                        Spacer(minLength: 0)
                        if current == db.id { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                    }
                    .font(.uiCallout).padding(.horizontal, 6).frame(height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct RollupConfig: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    let prop: NoteProperty

    var body: some View {
        let m = model.notes
        let config = prop.rollup ?? NoteRollup()
        let relations = m.schema(of: dbID).filter { $0.type == .relation }
        let relation = relations.first { $0.id == config.relation }
        let targets = relation?.target.map { m.schema(of: $0) } ?? []
        VStack(alignment: .leading, spacing: 10) {
            Text(L("“\(prop.name)”：顺着关联字段，把那边一个字段的值算一下")).font(.uiCaption).foregroundStyle(Theme.ink3)
                .fixedSize(horizontal: false, vertical: true)
            if relations.isEmpty {
                Text(L("这个数据库还没有关联字段：先加一个关联。")).font(.uiCaption).foregroundStyle(Theme.amber)
            }
            labeled(L("关联字段")) {
                Picker(L("关联字段"), selection: Binding(get: { config.relation }, set: { id in
                    m.updateProperty(dbID, prop.id) { p in p.rollup = NoteRollup(relation: id, target: "", function: p.rollup?.function ?? .showOriginal) }
                })) {
                    Text(L("选一个")).tag("")
                    ForEach(relations) { r in Text(verbatim: r.name).tag(r.id) }
                }
            }
            labeled(L("那边的字段")) {
                Picker(L("那边的字段"), selection: Binding(get: { config.target }, set: { id in
                    m.updateProperty(dbID, prop.id) { p in
                        var r = p.rollup ?? NoteRollup()
                        r.target = id
                        p.rollup = r
                    }
                })) {
                    Text(L("选一个")).tag("")
                    ForEach(targets) { t in Label(t.name, systemImage: t.type.symbol).tag(t.id) }
                }
                .disabled(relation == nil)
            }
            labeled(L("怎么算")) {
                Picker(L("怎么算"), selection: Binding(get: { config.function }, set: { f in
                    m.updateProperty(dbID, prop.id) { p in
                        var r = p.rollup ?? NoteRollup()
                        r.function = f
                        p.rollup = r
                    }
                })) {
                    ForEach(NoteRollupFunction.allCases, id: \.self) { f in Text(verbatim: f.title).tag(f) }
                }
            }
        }
        .padding(12)
        .frame(width: 320, alignment: .leading)
    }

    private func labeled(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: title).font(.uiCallout).foregroundStyle(Theme.ink2).frame(width: 74, alignment: .leading)
            content().labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 公式：多行的输入框，下面是第一行算出来的预览（写错了显示原因），点字段名插进 prop("…")，再给几个常用写法
struct FormulaEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let dbID: String
    let prop: NoteProperty
    @State private var draft = ""
    @State private var loaded = false

    static let functions = "if  ifs  empty  length  contains  replace  replaceAll  lower  upper  trim  concat  join  slice  "
        + "toNumber  format  round  floor  ceil  abs  sqrt  min  max  sum  now  today  dateAdd  dateSubtract  dateBetween  "
        + "formatDate  year  month  day"

    var body: some View {
        let m = model.notes
        let fields = m.schema(of: dbID).filter { $0.id != prop.id }
        VStack(alignment: .leading, spacing: 10) {
            Text(L("公式：\(prop.name)")).font(.uiCallout.weight(.semibold)).foregroundStyle(Theme.ink)
            TextEditor(text: $draft)
                .font(.geistMono(12.5))
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: 84)
                .background(Theme.overlay(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            preview(m)
            Text(L("点字段插进公式")).font(.uiCaption2).foregroundStyle(Theme.ink3)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 4, alignment: .leading)], alignment: .leading, spacing: 4) {
                ForEach(fields) { f in
                    Button { insert(f.name) } label: {
                        Label(f.name, systemImage: f.type.symbol).font(.uiCaption).lineLimit(1)
                            .padding(.horizontal, 6).frame(height: 22)
                            .background(Theme.overlay(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.ink2)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(L("常用写法")).font(.uiCaption2).foregroundStyle(Theme.ink3)
                example(L("prop(\"单价\") * prop(\"数量\")"), L("算数：+ - * / % ^"))
                example(L("if(prop(\"完成\"), \"✅\", \"⏳\")"), L("条件；比较用 == != > <，再加 and or not"))
                example(L("prop(\"名称\") + \"（\" + prop(\"作者\") + \"）\""), L("文字接起来"))
                example(L("dateBetween(prop(\"截止\"), now(), \"days\")"), L("还有几天"))
                example(L("formatDate(prop(\"日期\"), \"YYYY-MM-DD\")"), L("日期写成文字"))
                Text(verbatim: Self.functions).font(.geistMono(10.5)).foregroundStyle(Theme.ink4)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 2)
            }
            HStack {
                Spacer()
                Button(L("完成")) {
                    commit()
                    dismiss()
                }
                .buttonStyle(StudioButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 440, alignment: .leading)
        .onAppear {
            guard !loaded else { return }
            draft = prop.formula ?? ""
            loaded = true
        }
        // 点开别处关掉弹出框时也存上
        .onDisappear { commit() }
    }

    @ViewBuilder
    private func preview(_ m: NotesModel) -> some View {
        let ctx = m.databaseContext()
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        // 预览用第一行（按创建的先后）
        let first = m.rows(of: dbID).first
        if text.isEmpty {
            Text(L("写一个表达式，比如 prop(\"评分\") * 2")).font(.uiCaption).foregroundStyle(Theme.ink3)
        } else if case .failure(let e) = ctx.expression(text) {
            Label(e.message, systemImage: "exclamationmark.triangle").font(.uiCaption).foregroundStyle(Theme.danger)
        } else if let first {
            let v = ctx.evaluate(text, row: first)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(L("“\(first.displayTitle)”这一行：")).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
                if let message = v.errorMessage {
                    Label(message, systemImage: "exclamationmark.triangle").font(.uiCaption).foregroundStyle(Theme.danger)
                } else {
                    Text(verbatim: NoteDatabase.displayComputed(v, prop, calendar: ctx.calendar) ?? L("（空）"))
                        .font(.geistMono(12)).foregroundStyle(Theme.ink).lineLimit(2)
                }
            }
        } else {
            Text(L("写得没问题；加一行就能看到算出来的值")).font(.uiCaption).foregroundStyle(Theme.ink3)
        }
    }

    private func example(_ code: String, _ note: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: code).font(.geistMono(11)).foregroundStyle(Theme.ink2).textSelection(.enabled)
            Text(verbatim: note).font(.uiCaption2).foregroundStyle(Theme.ink4)
        }
    }

    private func insert(_ name: String) {
        let call = "prop(\"" + name.replacingOccurrences(of: "\"", with: "\\\"") + "\")"
        if draft.isEmpty || draft.hasSuffix(" ") || draft.hasSuffix("(") || draft.hasSuffix("\n") {
            draft += call
        } else {
            draft += " " + call
        }
    }

    private func commit() {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard loaded, t != (prop.formula ?? "") else { return }
        model.notes.updateProperty(dbID, prop.id) { $0.formula = t.isEmpty ? nil : t }
        model.notes.flush()
    }
}

private struct PrefixEditor: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    let prop: NoteProperty
    @State private var prefix = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("编号前缀")).font(.uiCaption).foregroundStyle(Theme.ink3)
            TextField(L("比如 TASK"), text: $prefix)
                .textFieldStyle(.roundedBorder)
                .onSubmit { save() }
            Text(L("新行自动编下一个号，像这样：\(NoteDatabase.uniqueIDText(12, prefix: prefix))"))
                .font(.uiCaption2).foregroundStyle(Theme.ink4)
        }
        .padding(12)
        .frame(width: 250, alignment: .leading)
        .onAppear { prefix = prop.prefix ?? "" }
        .onDisappear { save() }
    }

    private func save() {
        let p = prefix.trimmingCharacters(in: .whitespaces)
        guard p != (prop.prefix ?? "") else { return }
        model.notes.updateProperty(dbID, prop.id) { $0.prefix = p.isEmpty ? nil : p }
        model.notes.flush()
    }
}

// MARK: - 关联的选择框

/// 选关联到的行：可以搜，点一下连上 / 断开；没有的可以直接在那边新建一行
struct RelationPicker: View {
    @Environment(AppModel.self) private var model
    let dbID: String
    let rowID: String
    let propID: String
    @State private var text = ""

    /// 列出来的最多几行（行很多时让人搜）
    static let limit = 50

    var body: some View {
        let m = model.notes
        let prop = m.schema(of: dbID).first { $0.id == propID }
        VStack(alignment: .leading, spacing: 8) {
            if let prop, let target = prop.target, let db = m.library[target], db.isDatabase {
                picker(m, prop: prop, target: db)
            } else {
                Text(L("先选要关联到哪个数据库")).font(.uiCaption).foregroundStyle(Theme.ink3)
                DatabaseChoiceList(dbID: dbID, propID: propID)
            }
        }
        .padding(12)
        .frame(width: 270, alignment: .leading)
    }

    @ViewBuilder
    private func picker(_ m: NotesModel, prop: NoteProperty, target db: NotePage) -> some View {
        let stored = m.library[rowID]?.meta.props?[propID]
        let selected = stored?.list ?? stored?.text.map { [$0] } ?? []
        let q = text.trimmingCharacters(in: .whitespaces)
        let candidates = m.rows(of: db.id).filter { $0.id != rowID }
        let matches = candidates.filter { q.isEmpty || $0.displayTitle.localizedCaseInsensitiveContains(q) }
        TextField(L("在“\(db.displayTitle)”里搜索"), text: $text)
            .textFieldStyle(.roundedBorder)
        ScrollIfLong(count: min(matches.count, Self.limit), limit: 9, height: 260) {
            ForEach(matches.prefix(Self.limit)) { r in
                Button { toggle(r.id, selected: selected, prop: prop) } label: {
                    HStack(spacing: 6) {
                        if let icon = r.meta.icon, !icon.isEmpty { Text(verbatim: icon) } else { Image(systemName: "doc.text").foregroundStyle(Theme.ink3) }
                        Text(verbatim: r.displayTitle).lineLimit(1)
                        Spacer(minLength: 0)
                        if selected.contains(r.id) { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                    }
                    .font(.uiCallout).padding(.horizontal, 6).frame(height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        if matches.count > Self.limit {
            Text(L("还有 \(matches.count - Self.limit) 行没列出来，搜一下")).font(.uiCaption2).foregroundStyle(Theme.ink3)
        } else if matches.isEmpty, q.isEmpty {
            Text(L("“\(db.displayTitle)”里还没有行")).font(.uiCaption).foregroundStyle(Theme.ink3)
        }
        if !q.isEmpty, !candidates.contains(where: { $0.displayTitle == q }) {
            Button { create(q, in: db.id, selected: selected, prop: prop) } label: {
                Label(L("在“\(db.displayTitle)”里新建“\(q)”"), systemImage: "plus").font(.uiCallout).lineLimit(1)
            }
            .buttonStyle(.plain).foregroundStyle(Theme.accent)
        }
        if !selected.isEmpty {
            Divider()
            Button(L("全部断开")) { model.notes.setValue(nil, row: rowID, prop: prop) }
                .buttonStyle(.plain).foregroundStyle(Theme.ink3).font(.uiCallout)
        }
    }

    private func toggle(_ id: String, selected: [String], prop: NoteProperty) {
        var ids = selected
        if let i = ids.firstIndex(of: id) { ids.remove(at: i) } else { ids.append(id) }
        model.notes.setValue(ids.isEmpty ? nil : .list(ids), row: rowID, prop: prop)
    }

    private func create(_ title: String, in target: String, selected: [String], prop: NoteProperty) {
        let m = model.notes
        guard let row = m.addRow(target), let titleProp = NoteDatabase.titleProperty(m.schema(of: target)) else { return }
        m.setValue(.text(title), row: row.id, prop: titleProp)
        toggle(row.id, selected: selected, prop: prop)
        m.flush()
        text = ""
    }
}

// MARK: - 表格底部的计算

/// 表格最下面一格：选了算什么就显示结果；没选时鼠标放上去才显示“计算”
struct CalculationCell: View {
    @Environment(AppModel.self) private var model
    let d: DatabaseLayout
    let prop: NoteProperty
    @State private var hover = false

    var body: some View {
        let m = model.notes
        let current = d.view.calculations[prop.id]
        Menu {
            Picker(L("计算"), selection: Binding(get: { current?.rawValue ?? "" }, set: { raw in
                m.updateView(d.dbID) { $0.calculations[prop.id] = NoteCalculation(rawValue: raw) }
            })) {
                Text(L("不计算")).tag("")
                ForEach(NoteDatabase.calculations(for: prop), id: \.self) { c in Text(verbatim: c.title).tag(c.rawValue) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 5) {
                Spacer(minLength: 0)
                if let current {
                    Text(verbatim: current.title).font(.uiCaption2).foregroundStyle(Theme.ink4).lineLimit(1)
                    Text(verbatim: NoteDatabase.calculate(current, prop: prop, rows: d.rows, in: d.ctx) ?? "—")
                        .font(.uiCaption.weight(.medium)).monospacedDigit().foregroundStyle(Theme.ink2).lineLimit(1)
                } else {
                    Text(L("计算")).font(.uiCaption2).foregroundStyle(Theme.ink4)
                    Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .semibold)).foregroundStyle(Theme.ink4)
                }
            }
            .opacity(current != nil || hover ? 1 : 0)
            .padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .onHover { hover = $0 }
    }
}
