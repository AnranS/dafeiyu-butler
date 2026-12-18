import AppKit
import ImageIO
import PomeloCore
import SwiftUI

// 数据库的列表、画廊、日历视图，和表格、列表、画廊共用的分组标题、卡片上的字段值

// MARK: - 分组

/// 组的名字：选项的小标签；勾选框是方框 + 已勾选 / 未勾选；没填的那一组是“没有 X”
struct GroupLabel: View {
    let option: NoteSelectOption?
    let prop: NoteProperty?

    var body: some View {
        if let o = option {
            if prop?.type == .checkbox {
                Label(o.name, systemImage: o.id == NoteDatabase.checkedGroup ? "checkmark.square.fill" : "square")
                    .font(.geist(11.5, .medium)).foregroundStyle(Theme.ink2)
            } else {
                OptionChip(option: o, status: prop?.type == .status)
            }
        } else {
            Text(L("没有\(prop?.name ?? "")")).font(.geist(11.5, .medium)).foregroundStyle(Theme.ink3)
        }
    }
}

/// 表格、列表、画廊里一组的标题：点一下收起 / 展开
struct GroupHeader: View {
    let option: NoteSelectOption?
    let prop: NoteProperty
    let count: Int
    let collapsed: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 7) {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.ink3)
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                GroupLabel(option: option, prop: prop)
                Text(verbatim: "\(count)").font(.geistMono(11)).foregroundStyle(Theme.ink3)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).frame(height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(collapsed ? L("展开这一组") : L("收起这一组"))
    }
}

/// 分了组的视图：一组一组排下来（组可以收起来）；没分组就是一整组
private struct Grouped<Content: View>: View {
    @Environment(AppModel.self) private var model
    let d: DatabaseLayout
    @ViewBuilder let content: (_ rows: [NotePage], _ key: String) -> Content

    var body: some View {
        let m = model.notes
        if let group = NoteDatabase.groupProperty(d.view, schema: d.schema) {
            ForEach(NoteDatabase.grouped(d.rows, by: group)) { g in
                let key = d.key(g.id)
                let collapsed = m.collapsedGroups.contains(key)
                GroupHeader(option: g.option, prop: group, count: g.rows.count, collapsed: collapsed) {
                    if collapsed { m.collapsedGroups.remove(key) } else { m.collapsedGroups.insert(key) }
                }
                .padding(.top, 6)
                if !collapsed {
                    content(g.rows, key)
                    NewRowButton { m.addRow(d.dbID, values: d.values(for: g, by: group)) }
                }
            }
        } else {
            content(d.rows, d.key(""))
            NewRowButton { m.addRow(d.dbID) }
        }
    }
}

// MARK: - 卡片上的字段值

/// 看板卡片、画廊卡片、列表行上一个字段的值（只读的小样子）
struct RowBadge: View {
    let row: NotePage
    let prop: NoteProperty
    let ctx: NoteDatabaseContext
    /// 前面写上字段名（数字、日期这种光看值不知道是什么的）
    var showName = false

    /// 有没有东西可显示（没勾的勾选框、空的不显示）
    static func hasValue(_ row: NotePage, _ prop: NoteProperty, _ ctx: NoteDatabaseContext) -> Bool {
        switch prop.type {
        case .checkbox: return NoteDatabase.stored(row, prop).map(NoteDatabase.isChecked) ?? false
        case .formula:
            if case .bool(let b) = ctx.computed(row, prop) { return b }
            return NoteDatabase.display(row, prop, in: ctx) != nil
        default: return NoteDatabase.display(row, prop, in: ctx) != nil
        }
    }

    var body: some View {
        let v = NoteDatabase.stored(row, prop)
        switch prop.type {
        case .select, .status:
            if let id = v?.text, let o = prop.option(id) { OptionChip(option: o, status: prop.type == .status) }
        case .multiSelect:
            HStack(spacing: 4) {
                ForEach(v?.list ?? [], id: \.self) { id in
                    if let o = prop.option(id) { OptionChip(option: o) }
                }
            }
        case .relation:
            HStack(spacing: 4) {
                ForEach(ctx.related(row, prop).prefix(3)) { RelationChip(page: $0) }
            }
        case .checkbox:
            Label(prop.name, systemImage: "checkmark.square.fill").font(.uiCaption).foregroundStyle(Theme.ink3)
        default:
            if prop.type == .formula, case .bool = ctx.computed(row, prop) {
                Label(prop.name, systemImage: "checkmark.square.fill").font(.uiCaption).foregroundStyle(Theme.ink3)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if showName { Text(verbatim: prop.name).foregroundStyle(Theme.ink4).lineLimit(1) }
                    Text(verbatim: NoteDatabase.display(row, prop, in: ctx) ?? "").foregroundStyle(Theme.ink2).lineLimit(2)
                }
                .font(.uiCaption)
            }
        }
    }
}

// MARK: - 列表

/// 列表：一行一条，左边图标和标题，右边几个字段
struct DatabaseList: View {
    let d: DatabaseLayout

    var body: some View {
        let shown = d.shown()
        VStack(alignment: .leading, spacing: 0) {
            Grouped(d: d) { rows, key in
                ListRows(d: d, rows: rows, shown: shown, key: key)
            }
        }
    }
}

private struct ListRows: View {
    @Environment(AppModel.self) private var model
    let d: DatabaseLayout
    let rows: [NotePage]
    let shown: [NoteProperty]
    let key: String

    var body: some View {
        let m = model.notes
        let limit = m.rowLimits[key] ?? DatabaseLayout.pageSize
        ForEach(rows.prefix(limit)) { row in
            ListRow(d: d, row: row, shown: shown)
        }
        if rows.count > limit {
            MoreRowsButton(remaining: rows.count - limit) { m.rowLimits[key] = limit + DatabaseLayout.pageSize }
        }
    }
}

private struct ListRow: View {
    @Environment(AppModel.self) private var model
    let d: DatabaseLayout
    let row: NotePage
    let shown: [NoteProperty]
    @State private var hover = false

    var body: some View {
        let m = model.notes
        HStack(spacing: 10) {
            // 图标占一样宽：有没有图标，标题都对齐
            Group {
                if let icon = row.meta.icon, !icon.isEmpty {
                    Text(verbatim: icon).font(.system(size: 14))
                } else {
                    Image(systemName: "doc.text").font(.system(size: 12)).foregroundStyle(Theme.ink3)
                }
            }
            .frame(width: 18)
            Text(verbatim: row.displayTitle).font(.uiCallout.weight(.medium))
                .foregroundStyle(row.meta.title.isEmpty ? Theme.ink3 : Theme.ink).lineLimit(1)
            Spacer(minLength: 16)
            HStack(spacing: 10) {
                ForEach(shown.filter { RowBadge.hasValue(row, $0, d.ctx) }.prefix(5)) { p in
                    RowBadge(row: row, prop: p, ctx: d.ctx).help(p.name)
                }
            }
        }
        .padding(.horizontal, 10).frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hover ? Theme.overlay(0.05) : .clear))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1).padding(.horizontal, 6) }
        .contentShape(Rectangle())
        .onTapGesture { m.open(row.id) }
        .onHover { hover = $0 }
        .contextMenu {
            Button(L("打开")) { m.open(row.id) }
            Button(L("删除这一行"), role: .destructive) { m.trashPage(row.id) }
        }
    }
}

// MARK: - 画廊

/// 画廊：一张张卡片，上面是这一行正文里的第一张图（没有图就是图标），下面是标题和字段
struct DatabaseGallery: View {
    let d: DatabaseLayout

    var body: some View {
        let shown = d.shown()
        VStack(alignment: .leading, spacing: 8) {
            Grouped(d: d) { rows, key in
                GalleryGrid(d: d, rows: rows, shown: shown, key: key)
            }
        }
    }
}

private struct GalleryGrid: View {
    @Environment(AppModel.self) private var model
    let d: DatabaseLayout
    let rows: [NotePage]
    let shown: [NoteProperty]
    let key: String

    var body: some View {
        let m = model.notes
        let limit = m.rowLimits[key] ?? DatabaseLayout.pageSize
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 210, maximum: 300), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
            ForEach(rows.prefix(limit)) { row in
                GalleryCard(d: d, row: row, shown: shown)
            }
        }
        .padding(.vertical, 4)
        if rows.count > limit {
            MoreRowsButton(remaining: rows.count - limit) { m.rowLimits[key] = limit + DatabaseLayout.pageSize }
        }
    }
}

private struct GalleryCard: View {
    @Environment(AppModel.self) private var model
    let d: DatabaseLayout
    let row: NotePage
    let shown: [NoteProperty]
    @State private var hover = false

    var body: some View {
        let m = model.notes
        let cover = m.coverPath(row)
        VStack(alignment: .leading, spacing: 0) {
            GalleryCover(row: row, path: cover)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    if cover != nil, let icon = row.meta.icon, !icon.isEmpty { Text(verbatim: icon).font(.system(size: 12)) }
                    Text(verbatim: row.displayTitle).font(.uiCallout.weight(.semibold))
                        .foregroundStyle(row.meta.title.isEmpty ? Theme.ink3 : Theme.ink).lineLimit(1)
                }
                ForEach(shown.filter { RowBadge.hasValue(row, $0, d.ctx) }.prefix(5)) { p in
                    RowBadge(row: row, prop: p, ctx: d.ctx, showName: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // 同一排的卡片一样高（按最高的那张）
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.overlay(hover ? 0.07 : 0.045)))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { m.open(row.id) }
        .onHover { hover = $0 }
        .contextMenu {
            Button(L("打开")) { m.open(row.id) }
            Button(L("删除这一行"), role: .destructive) { m.trashPage(row.id) }
        }
    }
}

/// 卡片上面的图：缩略图在后台解（只解到卡片要的大小），解好了记着；没有图时放这一行的图标
private struct GalleryCover: View {
    let row: NotePage
    let path: String?
    @State private var image: NSImage?

    var body: some View {
        Color.clear
            .frame(height: 132)
            .frame(maxWidth: .infinity)
            .background(Theme.overlay(0.04))
            .background { colorCover }
            .overlay {
                if let shown = image ?? path.flatMap({ NoteThumbnails.shared.cached($0) }) {
                    Image(nsImage: shown).resizable().scaledToFill()
                } else if path == nil {
                    if let icon = row.meta.icon, !icon.isEmpty {
                        Text(verbatim: icon).font(.system(size: 42))
                    } else {
                        Image(systemName: "doc.text").font(.system(size: 26, weight: .light)).foregroundStyle(Theme.ink4)
                    }
                }
            }
            .clipped()
            .task(id: path) {
                guard let path else {
                    image = nil
                    return
                }
                image = await NoteThumbnails.shared.load(path)
            }
    }

    /// 这一行设的渐变、纯色封面（没有图片时垫在图标下面）
    @ViewBuilder private var colorCover: some View {
        if path == nil {
            switch NoteCover.kind(row.meta.cover ?? "") {
            case .gradient(let n):
                let (a, b) = NoteCover.gradient(n)
                LinearGradient(colors: [Self.color(a), Self.color(b)], startPoint: .topLeading, endPoint: .bottomTrailing)
            case .color(let c):
                Self.color(NoteCover.hex(c))
            default:
                EmptyView()
            }
        }
    }

    static func color(_ hex: String) -> Color { Color(hex: UInt32(hex.dropFirst(), radix: 16) ?? 0x888888) }
}

/// 画廊封面的缩略图：ImageIO 直接解成小图（不解原图），放在内存缓存里
@MainActor
final class NoteThumbnails {
    static let shared = NoteThumbnails()
    /// 最长边：卡片 300pt 宽，Retina 下 600 像素够了
    nonisolated static let maxPixels = 600

    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 300
        c.totalCostLimit = 96 << 20
        return c
    }()
    /// 解不出来的（不是图、文件不在了）：别反复去读
    private var failed = Set<String>()

    func cached(_ path: String) -> NSImage? { cache.object(forKey: path as NSString) }

    func load(_ path: String) async -> NSImage? {
        if let image = cached(path) { return image }
        guard !failed.contains(path) else { return nil }
        let cg = await Task.detached(priority: .utility) { Self.decode(path) }.value
        guard let cg else {
            failed.insert(path)
            return nil
        }
        return keep(cg, for: path)
    }

    /// 调试截图：当场解好（截图不等后台）
    func preload(_ path: String) {
        guard cached(path) == nil, let cg = Self.decode(path) else { return }
        _ = keep(cg, for: path)
    }

    private func keep(_ cg: CGImage, for path: String) -> NSImage {
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(image, forKey: path as NSString, cost: cg.width * cg.height * 4)
        return image
    }

    nonisolated static func decode(_ path: String) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }
}

// MARK: - 日历

/// 日历：一个月一页，每一天列出那天的行；行可以拖到别的日子（改日期），鼠标放到某一天上可以在那天新建
struct DatabaseCalendar: View {
    @Environment(AppModel.self) private var model
    let d: DatabaseLayout
    @State private var showUndated = false

    var body: some View {
        let m = model.notes
        if let prop = NoteDatabase.calendarProperty(d.view, schema: d.schema) {
            let cal = d.ctx.calendar
            let month = m.calendarMonth[d.view.id] ?? Date()
            let days = NoteDatabase.calendarDays(month: month, calendar: cal)
            let buckets = NoteDatabase.calendarBuckets(d.rows, by: prop, in: d.ctx)
            let today = NoteFormula.dateText(Date(), time: false, calendar: cal)
            let thisMonth = cal.component(.month, from: month)
            VStack(alignment: .leading, spacing: 8) {
                header(month: month, undated: buckets.undated, cal: cal)
                HStack(spacing: 0) {
                    ForEach(Array(Self.weekdays(cal).enumerated()), id: \.offset) { _, s in
                        Text(verbatim: s).font(.uiCaption).foregroundStyle(Theme.ink3)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 6)
                    }
                }
                VStack(spacing: 0) {
                    ForEach(0..<(days.count / 7), id: \.self) { w in
                        HStack(spacing: 0) {
                            ForEach(days[(w * 7)..<(w * 7 + 7)], id: \.self) { day in
                                let key = NoteFormula.dateText(day, time: false, calendar: cal)
                                CalendarDay(d: d, prop: prop, day: day, key: key, inMonth: cal.component(.month, from: day) == thisMonth,
                                            isToday: key == today, rows: buckets.days[key] ?? [])
                            }
                        }
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .padding(.bottom, 8)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("日历按日期排：先加一个日期字段").font(.uiCallout).foregroundStyle(Theme.ink3)
                Button { m.addProperty(d.dbID, type: .date) } label: { Label(L("加一个日期字段"), systemImage: "calendar.badge.plus") }
                    .buttonStyle(StudioButtonStyle(kind: .secondary))
            }
            .padding(12)
        }
    }

    private func header(month: Date, undated: [NotePage], cal: Calendar) -> some View {
        let m = model.notes
        func go(_ n: Int) { m.calendarMonth[d.view.id] = cal.date(byAdding: .month, value: n, to: month) }
        return HStack(spacing: 8) {
            Text(verbatim: Self.monthTitle(month, cal)).font(.geist(15, .semibold)).foregroundStyle(Theme.ink)
            Spacer()
            if !undated.isEmpty {
                Button { showUndated = true } label: {
                    Label(L("没有日期 \(undated.count)"), systemImage: "calendar.badge.exclamationmark").font(.uiCallout)
                }
                .buttonStyle(.plain).foregroundStyle(Theme.ink3)
                .popover(isPresented: $showUndated, arrowEdge: .bottom) { UndatedList(rows: undated) }
            }
            Button { go(-1) } label: { Image(systemName: "chevron.left").frame(width: 22, height: 22).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(Theme.ink2).help(L("上个月"))
            Button(L("今天")) { m.calendarMonth[d.view.id] = nil }
                .buttonStyle(StudioButtonStyle(kind: .quiet))
            Button { go(1) } label: { Image(systemName: "chevron.right").frame(width: 22, height: 22).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(Theme.ink2).help(L("下个月"))
        }
    }

    /// 界面语言的写法：2026年12月 / December 2026
    static func monthTitle(_ month: Date, _ cal: Calendar) -> String {
        let f = DateFormatter()
        f.calendar = cal
        f.timeZone = cal.timeZone
        f.locale = Locale(identifier: L10n.isEnglish ? "en" : "zh-Hans")
        f.setLocalizedDateFormatFromTemplate("yMMMM")
        return f.string(from: month)
    }

    /// 表头的星期，从 calendar.firstWeekday 那天开始
    static func weekdays(_ cal: Calendar) -> [String] {
        var c = cal
        c.locale = Locale(identifier: L10n.isEnglish ? "en" : "zh-Hans")
        let symbols = c.shortStandaloneWeekdaySymbols
        let first = cal.firstWeekday - 1
        return (0..<7).map { symbols[(first + $0) % 7] }
    }
}

private struct CalendarDay: View {
    @Environment(AppModel.self) private var model
    let d: DatabaseLayout
    let prop: NoteProperty
    let day: Date
    /// "2026-12-17"
    let key: String
    let inMonth: Bool
    let isToday: Bool
    let rows: [NotePage]
    @State private var hover = false
    @State private var targeted = false
    @State private var showAll = false

    /// 一天最多列几个，多的点“还有几个”看
    static let visible = 3

    var body: some View {
        let m = model.notes
        // 只有普通的日期字段能拖、能在某一天新建（创建时间、公式是算出来的）
        let editable = prop.type == .date
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(verbatim: "\(d.ctx.calendar.component(.day, from: day))")
                    .font(.geistMono(11, isToday ? .semibold : .regular))
                    .foregroundStyle(isToday ? Theme.onAccent : inMonth ? Theme.ink2 : Theme.ink4)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(Circle().fill(isToday ? Theme.accent : .clear))
                Spacer(minLength: 0)
                if editable && hover {
                    Button { m.addRow(d.dbID, values: [prop.id: .text(key)], open: true) } label: {
                        Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).frame(width: 18, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.ink3).help(L("在这一天新建"))
                }
            }
            ForEach(rows.prefix(Self.visible)) { row in CalendarChip(row: row, draggable: editable) }
            if rows.count > Self.visible {
                Button { showAll = true } label: {
                    Text(L("还有 \(rows.count - Self.visible) 个")).font(.uiCaption2).foregroundStyle(Theme.ink3).padding(.leading, 4)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showAll, arrowEdge: .bottom) { UndatedList(rows: rows, title: key) }
            }
            Spacer(minLength: 0)
        }
        .padding(5)
        .frame(maxWidth: .infinity, minHeight: 104, maxHeight: 104, alignment: .topLeading)
        .background(targeted ? Theme.accent.opacity(0.10) : inMonth ? Color.clear : Theme.overlay(0.025))
        .overlay(Rectangle().stroke(Theme.line, lineWidth: 0.5))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .dropDestination(for: String.self) { ids, _ in
            guard editable else { return false }
            for id in ids { m.moveRow(id, to: key, prop: prop) }
            return true
        } isTargeted: { targeted = $0 && editable }
    }
}

private struct CalendarChip: View {
    @Environment(AppModel.self) private var model
    let row: NotePage
    let draggable: Bool

    var body: some View {
        let m = model.notes
        let chip = HStack(spacing: 3) {
            if let icon = row.meta.icon, !icon.isEmpty { Text(verbatim: icon).font(.system(size: 10)) }
            Text(verbatim: row.displayTitle).lineLimit(1)
        }
        .font(.uiCaption).foregroundStyle(row.meta.title.isEmpty ? Theme.ink3 : Theme.ink)
        .padding(.horizontal, 5).frame(height: 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.overlay(0.08)))
        .contentShape(Rectangle())
        .onTapGesture { m.open(row.id) }
        .help(row.displayTitle)
        if draggable { chip.draggable(row.id) } else { chip }
    }
}

/// 一串行（没有日期的、某一天的全部）：点一下打开
private struct UndatedList: View {
    @Environment(AppModel.self) private var model
    let rows: [NotePage]
    var title: String?

    var body: some View {
        let m = model.notes
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title ?? L("没有日期的行")).font(.uiCaption).foregroundStyle(Theme.ink3)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(rows.prefix(300)) { r in
                        Button { m.open(r.id) } label: {
                            HStack(spacing: 6) {
                                if let icon = r.meta.icon, !icon.isEmpty { Text(verbatim: icon) } else { Image(systemName: "doc.text").foregroundStyle(Theme.ink3) }
                                Text(verbatim: r.displayTitle).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .font(.uiCallout).padding(.horizontal, 6).frame(height: 26).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(height: min(CGFloat(rows.count) * 28 + 4, 300))
        }
        .padding(12)
        .frame(width: 240)
    }
}
