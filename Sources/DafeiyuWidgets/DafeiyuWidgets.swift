import DafeiyuWidgetUI
import SwiftUI
import WidgetKit

// 大肥鱼管家的桌面小组件（WidgetKit 扩展，打包在 Dafeiyu.app/Contents/PlugIns/DafeiyuWidgets.appex）。
// 数据来自 App 写的快照（WidgetSnapshotStore），磁盘和内存由小组件自己读；App 在数据变化时通知小组件刷新，
// 小组件自己也每 15 分钟重新读一次。点小组件打开 App 对应的页面。

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
    let live: WidgetSnapshot.SystemInfo?
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: Date(), snapshot: WidgetSamples.sample(), live: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        let snapshot = WidgetSnapshotStore.read()
        // 小组件库里的预览：还没有数据时用示例数据
        completion(SnapshotEntry(date: Date(), snapshot: snapshot ?? (context.isPreview ? WidgetSamples.sample() : nil),
                                 live: WidgetSystemProbe.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let now = Date()
        let entry = SnapshotEntry(date: now, snapshot: WidgetSnapshotStore.read(), live: WidgetSystemProbe.read())
        completion(Timeline(entries: [entry], policy: .after(now.addingTimeInterval(15 * 60))))
    }
}

/// 小组件库里的名字跟随 App 的语言
private var galleryLanguage: WidgetLanguage { WidgetLanguage(snapshot: WidgetSnapshotStore.read()?.lang) }

private func size(_ family: WidgetFamily) -> WidgetSize { family == .systemSmall ? .small : .medium }

struct AIQuotaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "DafeiyuAIQuota", provider: SnapshotProvider()) { entry in
            AIQuotaEntryView(entry: entry)
                .containerBackground(for: .widget) { WidgetBackground() }
                .widgetURL(URL(string: "dafeiyu://ai"))
        }
        .configurationDisplayName(WL("AI 余量", galleryLanguage))
        .description(WL("Codex、Claude Code 等订阅的 5 小时、每周额度还剩多少，什么时候重置", galleryLanguage))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct AIQuotaEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry
    var body: some View { AIQuotaWidgetView(snapshot: entry.snapshot, size: size(family)) }
}

struct TokensWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "DafeiyuTokens", provider: SnapshotProvider()) { entry in
            TokensEntryView(entry: entry)
                .containerBackground(for: .widget) { WidgetBackground() }
                .widgetURL(URL(string: "dafeiyu://ai"))
        }
        .configurationDisplayName(WL("今日 Token", galleryLanguage))
        .description(WL("今天 Claude Code、Codex、Antigravity 用了多少 token，最近 7 天的趋势", galleryLanguage))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct TokensEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry
    var body: some View { TokensWidgetView(snapshot: entry.snapshot, size: size(family)) }
}

struct SystemWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "DafeiyuSystem", provider: SnapshotProvider()) { entry in
            SystemEntryView(entry: entry)
                .containerBackground(for: .widget) { WidgetBackground() }
                .widgetURL(URL(string: "dafeiyu://clean"))
        }
        .configurationDisplayName(WL("电脑状态", galleryLanguage))
        .description(WL("磁盘可用空间、内存，以及可以清理多少", galleryLanguage))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct SystemEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry
    var body: some View { SystemWidgetView(snapshot: entry.snapshot, live: entry.live, size: size(family)) }
}

struct DevWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "DafeiyuDev", provider: SnapshotProvider()) { entry in
            DevEntryView(entry: entry)
                .containerBackground(for: .widget) { WidgetBackground() }
                .widgetURL(URL(string: "dafeiyu://services"))
        }
        .configurationDisplayName(WL("开发", galleryLanguage))
        .description(WL("正在监听的端口、还有没提交改动的项目", galleryLanguage))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct DevEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry
    var body: some View { DevWidgetView(snapshot: entry.snapshot, size: size(family)) }
}

@main
struct DafeiyuWidgetBundle: WidgetBundle {
    var body: some Widget {
        AIQuotaWidget()
        TokensWidget()
        SystemWidget()
        DevWidget()
    }
}
