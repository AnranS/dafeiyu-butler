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
    /// 清理过程中按了“停止”，正在等手上这个文件删完
    private(set) var stoppingClean = false
    /// 上一次清理是中途停下的：结果页上说一声，点“完成”后重新扫描
    private(set) var stoppedEarly = false
    /// “退出并清理”时没退掉的应用（bundle id → 名字）：它们的条目这次没清，结果页上要说是哪几个
    private(set) var heldBackNames: [String: String] = [:]

    /// 结果页上的一句话：哪些应用没退掉、它们的条目没清（没有这种情况时为 nil）
    var heldBackNote: String? {
        guard let skips = report?.skippedForRunningApps, !skips.isEmpty else { return nil }
        let names = skips.map { heldBackNames[$0.bundleID] ?? $0.bundleID }.joined(separator: L("、"))
        let count = skips.reduce(0) { $0 + $1.items }
        let bytes = skips.reduce(Int64(0)) { $0 + $1.bytes }
        return L("\(names) 没有退出，相关的 \(count) 项（\(ByteFormat.string(bytes))）这次没有清理，还留在列表里。退出它之后可以再清一次")
    }

    @ObservationIgnored private var cancel = CancelToken()
    /// 这批结果是按哪份忽略列表扫出来的（之后列表改过，清理前要按新的再筛一遍，见 JunkIgnoreList）
    @ObservationIgnored private var ignoredAtScan: [String] = []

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
        // 正在清理时不开始新的扫描：取消标记是共用的，会把清理也一起打断，两边的结果还会互相覆盖
        guard phase != .cleaning else { return }
        cancel.cancel()
        let token = CancelToken()
        cancel = token
        stoppedEarly = false
        phase = .scanning
        progress = JunkScanner.Progress(phase: L("准备中…"), fraction: 0, foundBytes: 0)
        let ignored = app.prefs.ignoredPaths
        let fda = Permissions.hasFullDiskAccess()
        app.hasFullDiskAccess = fda
        let start = Date()
        Task { [self] in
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
            self.ignoredAtScan = ignored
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
        guard phase == .results else { return }
        Task {
            // 扫描之后忽略列表改过的话，先按现在的列表整理结果，确认框里的大小和项数才对
            await applyCurrentIgnoreList()
            guard phase == .results, !selectedItems.isEmpty else { return }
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
    }

    /// 扫描之后忽略列表变了：按现在的列表把结果整理一遍（落在忽略位置里的从列表里拿掉）。
    /// 要解析符号链接，放在后台做；没变过时什么都不做
    private func applyCurrentIgnoreList() async {
        let ignored = app.prefs.ignoredPaths
        guard ignored != ignoredAtScan else { return }
        let before = items
        let adjusted = await Task.detached(priority: .userInitiated) { JunkIgnoreList.apply(ignored, to: before) }.value
        // 等的这一下里结果换过了（比如重新扫描了）：那份结果自己会带上新的忽略列表，这里不动
        guard items == before else { return }
        ignoredAtScan = ignored
        guard adjusted != before else { return }
        items = adjusted
        selected.formIntersection(adjusted.map(\.id))
        if let f = focusedCategory, items(in: f).isEmpty { focusedCategory = categories.first?.category }
    }

    var needsAdmin: Bool {
        selectedItems.contains { $0.targets.contains { $0.target.needsAdmin } || $0.commands.contains { $0.needsAdmin } }
    }

    var cautionSelected: [JunkItem] { selectedItems.filter { $0.safety != .safe } }

    func clean(quitApps: Bool) {
        showConfirm = false
        guard phase != .cleaning else { return }
        let picked = selectedItems
        guard !picked.isEmpty else { return }
        let trash = app.prefs.trashUserData
        // 忽略列表读现在的，不用扫描时的那份：扫描之后才加进去的位置也不能删
        let ignored = app.prefs.ignoredPaths
        let quitIDs = quitApps ? runningApps.map(\.bundleID) : []
        let names = Dictionary(runningApps.map { ($0.bundleID, $0.name) }, uniquingKeysWith: { a, _ in a })
        let token = CancelToken()
        cancel = token
        stoppingClean = false
        stoppedEarly = false
        heldBackNames = names
        phase = .cleaning
        cleanProgress = JunkCleaner.Progress(title: L("准备中…"), fraction: 0, freedBytes: 0)
        Task { [self] in
            let (report, processed, heldBack) = await Task.detached(priority: .userInitiated) { () -> (RemovalReport, Int, [JunkItem]) in
                var toClean = JunkIgnoreList.apply(ignored, to: picked)
                guard !toClean.isEmpty else { return (RemovalReport(), 0, []) }
                var held: (clean: [JunkItem], skipped: [JunkItem], report: RemovalReport) = (toClean, [], RemovalReport())
                if !quitIDs.isEmpty {
                    onMain { [weak self] in self?.showCleanProgress(JunkCleaner.Progress(title: L("正在退出相关应用…"), fraction: 0, freedBytes: 0)) }
                    // 有的应用退不掉（弹着“要不要保存”的对话框、或者干脆不理）：它的条目这次不清，免得清掉正在用的数据
                    held = JunkCleaner.holdBack(toClean, stillRunning: RunningApps.quit(quitIDs), names: names)
                    toClean = held.clean
                }
                guard !token.isCancelled, !toClean.isEmpty else { return (held.report, 0, held.skipped) }
                // 中途停下时，记录里写“处理了几项”
                let started = Locked(0)
                var r = JunkCleaner().clean(items: toClean, trashUserData: trash, allowAdmin: true, progress: { p in
                    started.withLock { $0 = max($0, p.itemsStarted) }
                    onMain { [weak self] in self?.showCleanProgress(p) }
                }, cancel: token)
                r.merge(held.report)
                return (r, token.isCancelled ? min(toClean.count, started.withLock { $0 }) : toClean.count, held.skipped)
            }.value
            let stopped = token.isCancelled
            self.report = report
            self.app.recordCleanup(module: AppSection.junk.titleKey, report: report, items: processed)
            // 勾选的条目从列表里拿掉：清掉的不用再列，落在忽略位置里的本来也不该再出现。
            // 中途停下的，没来得及清的也先拿掉，点“完成”后重新扫描一遍，以磁盘上的实际情况为准。
            // 因为应用没退掉而没清的留在列表里（还勾着）：应用退了可以直接再清
            let pickedIDs = Set(picked.map(\.id)).subtracting(heldBack.map(\.id))
            self.items.removeAll { pickedIDs.contains($0.id) }
            self.selected.subtract(pickedIDs)
            self.stoppingClean = false
            self.stoppedEarly = stopped
            self.phase = .done
        }
    }

    /// 清理进度；按了“停止”之后不再更新（界面上显示的是“正在停止…”）
    private func showCleanProgress(_ p: JunkCleaner.Progress) {
        guard phase == .cleaning, !stoppingClean else { return }
        cleanProgress = p
    }

    /// 停止清理：手上这个文件删完就停，已经删掉的不会回来（移到废纸篓的还在废纸篓里）。
    /// 等管理员密码的那一步停不了，要在系统的密码框里点取消
    func cancelClean() {
        guard phase == .cleaning, !stoppingClean else { return }
        stoppingClean = true
        cancel.cancel()
    }

    func finish() {
        report = nil
        if stoppedEarly {
            // 清理是中途停下的：哪些清掉了、哪些还在，重新扫描一遍
            startScan()
            return
        }
        if items.isEmpty {
            phase = .idle
        } else {
            phase = .results
            if let f = focusedCategory, items(in: f).isEmpty { focusedCategory = categories.first?.category }
        }
    }

    func emptyTrash() async {
        let emptied = await TrashEmptier.run()
        if var rep = report {
            TrashEmptier.merge(emptied, into: &rep)
            report = rep
        }
        app.recordCleanup(module: LKey("清空废纸篓"), report: emptied, items: 1)
    }
}
