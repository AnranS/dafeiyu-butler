import AppKit
import Observation
import PomeloCore
import SwiftUI

struct RunningAppInfo: Identifiable, Hashable {
    var id: String { bundleID }
    let bundleID: String
    let name: String
}

@MainActor
@Observable
final class JunkViewModel {
    enum Phase { case idle, scanning, results, cleaning, done }

    @ObservationIgnored unowned let app: AppModel

    var phase: Phase = .idle
    var progress: JunkScanner.Progress?
    var items: [JunkItem] = []
    var selected: Set<String> = []
    var focusedCategory: JunkCategory?
    var expanded: Set<String> = []
    var cleanProgress: JunkCleaner.Progress?
    var report: RemovalReport?
    var showConfirm = false
    var runningApps: [RunningAppInfo] = []
    var scanDuration: TimeInterval = 0

    @ObservationIgnored private var cancel = CancelToken()

    init(app: AppModel) { self.app = app }

    // MARK: 派生数据

    var categories: [JunkCategoryResult] {
        let grouped = Dictionary(grouping: items, by: \.category)
        return grouped.map { JunkCategoryResult(category: $0.key, items: $0.value.sorted { $0.size > $1.size }) }
            .sorted { $0.totalSize > $1.totalSize }
    }

    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }
    var selectedItems: [JunkItem] { items.filter { selected.contains($0.id) } }
    var selectedSize: Int64 { selectedItems.reduce(0) { $0 + $1.size } }

    func items(in category: JunkCategory) -> [JunkItem] {
        items.filter { $0.category == category }.sorted { $0.size > $1.size }
    }

    func state(for category: JunkCategory) -> CheckState {
        let list = items(in: category)
        return CheckState(selected: list.filter { selected.contains($0.id) }.count, total: list.count)
    }

    func selectedSize(in category: JunkCategory) -> Int64 {
        items(in: category).filter { selected.contains($0.id) }.reduce(0) { $0 + $1.size }
    }

    func toggle(category: JunkCategory) {
        let list = items(in: category)
        if state(for: category) == .on {
            for i in list { selected.remove(i.id) }
        } else {
            for i in list { selected.insert(i.id) }
        }
    }

    func toggle(_ item: JunkItem) {
        if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
    }

    func selectRecommended() {
        selected = Set(items.filter(\.selectedByDefault).map(\.id))
    }

    // MARK: 扫描

    func startScan() {
        cancel.cancel()
        let token = CancelToken()
        cancel = token
        phase = .scanning
        progress = JunkScanner.Progress(phase: L("准备中…"), fraction: 0, foundBytes: 0)
        let ignored = app.prefs.ignoredPaths
        let fda = Permissions.hasFullDiskAccess()
        app.hasFullDiskAccess = fda
        let start = Date()
        Task {
            let catalog = await app.loadCatalog()
            let ownID = app.ownBundleID
            let result = await Task.detached(priority: .userInitiated) { () -> [JunkItem] in
                let ctx = JunkContext(catalog: catalog, ignoredPaths: ignored, hasFullDiskAccess: fda, ownBundleID: ownID)
                return JunkScanner(context: ctx).scan(progress: { p in
                    onMain { [weak self] in
                        guard let self, self.phase == .scanning else { return }
                        self.progress = p
                    }
                }, cancel: token)
            }.value
            guard !token.isCancelled else { return }
            self.items = result
            self.scanDuration = Date().timeIntervalSince(start)
            self.selectRecommended()
            self.focusedCategory = self.categories.first?.category
            self.expanded = []
            self.phase = .results
        }
    }

    func cancelScan() {
        cancel.cancel()
        phase = items.isEmpty ? .idle : .results
    }

    // MARK: 清理

    func prepareClean() {
        let running = RunningApps.runningBundleIDs()
        let own = app.ownBundleID
        var seen = Set<String>()
        var list: [RunningAppInfo] = []
        for item in selectedItems {
            for bid in item.bundleIDs where running.contains(bid) && bid != own && !seen.contains(bid) {
                seen.insert(bid)
                let name = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first?.localizedName ?? bid
                list.append(RunningAppInfo(bundleID: bid, name: name))
            }
        }
        runningApps = list
        showConfirm = true
    }

    var needsAdmin: Bool {
        selectedItems.contains { $0.targets.contains { $0.target.needsAdmin } || $0.commands.contains { $0.needsAdmin } }
    }

    var cautionSelected: [JunkItem] { selectedItems.filter { $0.safety != .safe } }

    func clean(quitApps: Bool) {
        showConfirm = false
        let toClean = selectedItems
        guard !toClean.isEmpty else { return }
        let trash = app.prefs.trashUserData
        let quitIDs = quitApps ? runningApps.map(\.bundleID) : []
        let token = CancelToken()
        cancel = token
        phase = .cleaning
        cleanProgress = JunkCleaner.Progress(title: L("准备中…"), fraction: 0, freedBytes: 0)
        Task {
            let report = await Task.detached(priority: .userInitiated) { () -> RemovalReport in
                if !quitIDs.isEmpty {
                    onMain { [weak self] in self?.cleanProgress = JunkCleaner.Progress(title: L("正在退出相关应用…"), fraction: 0, freedBytes: 0) }
                    _ = RunningApps.quit(quitIDs)
                }
                return JunkCleaner().clean(items: toClean, trashUserData: trash, allowAdmin: true, progress: { p in
                    onMain { [weak self] in self?.cleanProgress = p }
                }, cancel: token)
            }.value
            self.report = report
            self.app.recordCleanup(module: AppSection.junk.titleKey, report: report, items: toClean.count)
            let cleanedIDs = Set(toClean.map(\.id))
            self.items.removeAll { cleanedIDs.contains($0.id) }
            self.selected.subtract(cleanedIDs)
            self.phase = .done
        }
    }

    func finish() {
        report = nil
        if items.isEmpty {
            phase = .idle
        } else {
            phase = .results
            if let f = focusedCategory, items(in: f).isEmpty { focusedCategory = categories.first?.category }
        }
    }

    func emptyTrash() {
        Task.detached {
            let target = CleanTarget(path: Paths.join(Paths.home, ".Trash"), mode: .contents, allowUnlock: true)
            let r = Remover().remove(target, method: .permanent, origin: .rule)
            onMain { [weak self] in
                guard let self else { return }
                if var rep = self.report {
                    rep.freedBytes += r.freedBytes
                    rep.trashedBytes = 0
                    self.report = rep
                }
                self.app.recordCleanup(module: LKey("清空废纸篓"), report: r, items: 1)
            }
        }
    }
}
