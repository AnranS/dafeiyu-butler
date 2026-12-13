import Foundation

/// 示例数据：小组件库里的预览、还没有数据时的占位、文档截图
public enum WidgetSamples {
    public static func sample(lang: String? = nil, now: Date = Date()) -> WidgetSnapshot {
        let language = lang ?? WidgetLanguage(snapshot: nil).rawValue
        let accounts = [
            WidgetSnapshot.Account(id: "claude", provider: "claude", name: "Claude Max", plan: "max", windows: [
                .init(minutes: 300, usedPercent: 63, resetsAt: now.addingTimeInterval(2 * 3600 + 14 * 60)),
                .init(minutes: 10_080, usedPercent: 38, resetsAt: now.addingTimeInterval(3 * 86_400 + 5 * 3600)),
            ], sampledAt: now.addingTimeInterval(-120)),
            WidgetSnapshot.Account(id: "codex", provider: "codex", name: "Codex Pro", plan: "pro", windows: [
                .init(minutes: 10_080, usedPercent: 32, resetsAt: now.addingTimeInterval(5 * 86_400 + 2 * 3600)),
            ], sampledAt: now.addingTimeInterval(-600)),
        ]
        let ai = WidgetSnapshot.AIInfo(accounts: accounts, tokensToday: 117_363_661, tokensTodayClaude: 98_412_500,
                                       tokensTodayCodex: 18_951_161, tokensWeek: 2_302_455_917,
                                       last7Days: [260_721_155, 786_627_464, 437_821_575, 356_574_069, 103_822_058, 210_504_282, 117_363_661],
                                       tokensAt: now.addingTimeInterval(-60))
        let system = WidgetSnapshot.SystemInfo(volumeName: "Macintosh HD", diskFree: 312_400_000_000, diskTotal: 994_660_000_000,
                                               memoryUsed: 21_800_000_000, memoryTotal: 36_000_000_000, cpu: 0.18,
                                               cleanable: 12_600_000_000, cleanedTotal: 86_300_000_000)
        return WidgetSnapshot(lang: language, updatedAt: now, system: system, ai: ai)
    }
}
