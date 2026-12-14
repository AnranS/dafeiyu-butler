import XCTest
@testable import PomeloCore

final class AutoCleanTests: XCTestCase {
    private func item(_ id: String, _ category: JunkCategory = .appCache, safety: Safety = .safe,
                      selected: Bool? = nil, admin: Bool = false, command: Bool = false,
                      bundleIDs: [String] = [], preferTrash: Bool? = nil) -> JunkItem {
        JunkItem(id: id, category: category, title: id, icon: .symbol("folder"),
                 targets: [CleanTarget(path: "/tmp/\(id)", mode: .contents, needsAdmin: admin)],
                 commands: command ? [CommandSpec(executable: "/usr/bin/true", arguments: [])] : [],
                 safety: safety, selectedByDefault: selected, bundleIDs: bundleIDs, preferTrash: preferTrash)
    }

    func testOnlySafeDefaultItemsWithoutAdminOrCommands() {
        let items = [
            item("cache"),
            item("logs", .logs),
            item("caution", safety: .caution),
            item("risky", .chat, safety: .risky),
            item("unselected", selected: false),
            item("admin", admin: true),
            item("command", .developer, command: true),
            item("trash", .trash),
            item("installer", .installers),
            item("keep-in-trash", preferTrash: true),
        ]
        let picked = AutoClean.eligible(items, running: [], own: "app.pomelo.cleaner").map(\.id)
        XCTAssertEqual(picked, ["cache", "logs"])
    }

    func testSkipsCachesOfRunningApps() {
        let items = [
            item("chrome", .browser, bundleIDs: ["com.google.Chrome"]),
            item("safari", .browser, bundleIDs: ["com.apple.Safari"]),
            item("own", bundleIDs: ["app.pomelo.cleaner"]),
        ]
        let picked = AutoClean.eligible(items, running: ["com.google.Chrome", "app.pomelo.cleaner"],
                                        own: "app.pomelo.cleaner").map(\.id)
        XCTAssertEqual(picked, ["safari", "own"])
    }

    func testDue() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(AutoClean.isDue(last: nil, interval: .weekly, now: now))
        XCTAssertFalse(AutoClean.isDue(last: now.addingTimeInterval(-3 * 86_400), interval: .weekly, now: now))
        XCTAssertTrue(AutoClean.isDue(last: now.addingTimeInterval(-7 * 86_400 + 300), interval: .weekly, now: now))
        XCTAssertFalse(AutoClean.isDue(last: now.addingTimeInterval(-20 * 3600), interval: .daily, now: now))
        XCTAssertTrue(AutoClean.isDue(last: now.addingTimeInterval(-86_400), interval: .daily, now: now))
    }
}
