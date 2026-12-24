import Observation
import PomeloCore
import SwiftUI

@MainActor
@Observable
final class SpaceLensViewModel {
    enum Phase { case idle, scanning, ready }

    @ObservationIgnored unowned let app: AppModel

    var phase: Phase = .idle
    var rootPath = Paths.home
    private(set) var root: FSNode?
    private(set) var current: FSNode?
    var selectedID: ObjectIdentifier?
    var progress: TreeScanner.Progress?
    var scanDuration: TimeInterval = 0
    /// FSNode 不是 Observable，删除后递增它来刷新界面
    var version = 0
    var pendingDelete: FSNode?
    var lastReport: RemovalReport?
    var failureMessage: String?

    /// 上一次分析的概况。结果本身（整棵目录树）在主窗口收起一分钟后、以及重新扫描开始时就释放了——
    /// 两百多万个文件的主目录要占几十 MB，没人看的时候不该一直占着——这几个数留着，回到页面时说得清“之前分析过什么”
    struct LastScan: Equatable {
        var path: String
        var title: String
        var size: Int64
        var fileCount: Int64
        var finished: Date
    }

    private(set) var lastScan: LastScan?
    /// 上一次的结果是被释放掉的（而不是从没分析过）：空白页上要说明
    private(set) var resultsReleased = false

    /// 进到一个目录时，它自己最多列出多少个文件；方块图第二层的子目录各列几个
    static let filesShownPerDirectory = 60
    static let filesShownInSubdirectory = 12

    /// 照片 / 音乐等图库及其内部：只能在对应 App 中管理
    func isProtectedLibrary(_ node: FSNode) -> Bool {
        let exts = ["photoslibrary", "photolibrary", "migratedphotolibrary", "aplibrary", "musiclibrary", "tvlibrary", "imovielibrary"]
        return node.lineage.contains { n in exts.contains((n.name as NSString).pathExtension.lowercased()) }
    }

    @ObservationIgnored private var cancel = CancelToken()

    init(app: AppModel) { self.app = app }

    static let dataVolume = "/System/Volumes/Data"

    var rootTitle: String {
        if rootPath == Paths.home { return L("主目录") }
        if rootPath == SpaceLensViewModel.dataVolume { return L("整个磁盘") }
        // 挂载点的文件夹名可能带“ 1”这样的后缀，用卷自己的名字
        if let v = scannedVolume { return v.name }
        return Paths.name(rootPath)
    }

    var selected: FSNode? {
        guard let id = selectedID, let current else { return nil }
        return current.children.first { $0.id == id }
    }

    func scan(path: String? = nil) {
        guard deleting == nil else { return }
        if let path { rootPath = path }
        cancel.cancel()
        let token = CancelToken()
        cancel = token
        // 旧的结果现在就放掉：不然新旧两棵树会同时占着内存，一直到新的扫完
        releaseTree()
        phase = .scanning
        progress = nil
        let target = rootPath
        let start = Date()
        Task { [self] in
            let node = await Task.detached(priority: .userInitiated) {
                TreeScanner.scan(root: target, cancel: token) { p in
                    onMain { [weak self] in
                        guard let self, self.phase == .scanning else { return }
                        self.progress = p
                    }
                }
            }.value
            guard !token.isCancelled else {
                // 停掉的扫描留下的半棵树，也不要在主线程上释放
                SpaceLensViewModel.deallocateOffMain(node)
                return
            }
            self.root = node
            self.current = node
            self.selectedID = nil
            self.scanDuration = Date().timeIntervalSince(start)
            self.resultsReleased = false
            self.lastScan = LastScan(path: target, title: self.rootTitle, size: node.size, fileCount: node.fileCount, finished: Date())
            self.phase = .ready
            self.loadDetails(for: node)
        }
    }

    func cancelScan() {
        cancel.cancel()
        // 开始扫描时旧结果就放掉了，所以停下来之后回到空白页；之前分析过的话，页面上会说明
        phase = root == nil ? .idle : .ready
        if root == nil, lastScan != nil { resultsReleased = true }
    }

    func open(_ node: FSNode) {
        guard node.isContainer else {
            selectedID = node.id
            return
        }
        // 节点得是现在这棵树上的（方块图上一帧留下的方块可能还指着已经释放的旧树）
        guard isLive(node) else { return }
        current = node
        selectedID = nil
        loadDetails(for: node)
    }

    func up() {
        if let p = current?.parent {
            current = p
            selectedID = nil
            loadDetails(for: p)
        }
    }

    /// 键盘上“进入”：进到选中的文件夹，并选中里面最大的一项，方便接着按 ↩ 往下走。
    /// 选中的是“其余 N 个较小的文件”时，把它们再多列一些出来
    @discardableResult
    func enterSelected() -> Bool {
        guard let sel = selected else { return false }
        if sel.kind == .aggregate {
            listMore()
            return true
        }
        guard sel.isContainer else { return false }
        open(sel)
        selectedID = current?.children.first?.id
        return true
    }

    /// 键盘上“返回上一级”：回去之后选中刚才所在的那个文件夹
    @discardableResult
    func leaveCurrent() -> Bool {
        guard let from = current, from.parent != nil else { return false }
        up()
        selectedID = from.id
        return true
    }

    // MARK: 按需列出小文件

    /// node 是不是现在这棵树上的节点
    private func isLive(_ node: FSNode) -> Bool {
        guard let root else { return false }
        return node === root || node.lineage.first === root
    }

    /// 扫描时只给目录和 1 MB 以上的文件建了节点（省内存，见 TreeScanner.Options）。
    /// 进到一个目录时，把它里面的小文件现列出来；方块图第二层要画的几个大子目录也各列最大的几个。
    /// 读目录在后台做，读完回主线程把“其余 N 个较小的文件”拆细
    private func loadDetails(for node: FSNode) {
        guard let root, phase == .ready else { return }
        // 先不读磁盘：没单独建节点的文件马上显示成一个汇总节点，第一帧的大小比例就是对的
        node.materializeAggregate()
        struct Job { let node: FSNode; let path: String; let limit: Int; let level: FSNode.Listing }
        var jobs: [Job] = []
        if node.listing < .full {
            jobs.append(Job(node: node, path: node.path, limit: SpaceLensViewModel.filesShownPerDirectory, level: .full))
        }
        // 方块图只给够大的子目录画第二层（占当前目录不到 0.5% 的方块里画不下东西）
        for c in node.children.prefix(300) where c.isContainer {
            guard c.materializeAggregate() != nil, c.listing == .none, jobs.count < 32,
                  c.size > 0, Double(c.size) >= Double(node.size) / 200 else { continue }
            jobs.append(Job(node: c, path: c.path, limit: SpaceLensViewModel.filesShownInSubdirectory, level: .brief))
        }
        guard !jobs.isEmpty else { return }
        let paths = jobs.map(\.path)
        Task {
            let listed = await Task.detached(priority: .userInitiated) { TreeScanner.listFiles(in: paths) }.value
            // 等的这一下里重新扫描过、或者结果被释放了：这些节点已经不在了
            guard self.root === root else { return }
            var changed = false
            for (job, files) in zip(jobs, listed) {
                guard self.isLive(job.node) else { continue }
                if let files, job.node.unfold(files, limit: job.limit) { changed = true }
                // 读不了的目录也算列过了：不用每次进来都再试一遍
                if job.node.listing < job.level { job.node.listing = job.level }
            }
            if changed { self.version += 1 }
        }
    }

    /// 当前目录的“其余 N 个较小的文件”再多列 200 个出来
    func listMore() {
        guard let root, let node = current, phase == .ready, node.materializeAggregate() != nil else { return }
        let path = node.path
        let limit = node.children.filter { $0.kind == .file }.count + 200
        Task {
            let listed = await Task.detached(priority: .userInitiated) { TreeScanner.listFiles(in: path, keep: limit + 200) }.value
            guard self.root === root, self.isLive(node), let listed else { return }
            if node.unfold(listed, limit: limit) { self.version += 1 }
        }
    }

    // MARK: 释放结果

    /// 主窗口收起一分钟、界面拆掉的时候调：把目录树放掉。正在删除时不放（删完要在树上把那一项摘掉）；
    /// 正在扫描时也不放（扫完的结果用户回来要看）
    func releaseForTeardown() {
        guard phase == .ready, deleting == nil, root != nil else { return }
        releaseTree()
        resultsReleased = true
        phase = .idle
    }

    /// 放掉整棵树。还没点确认的“删除…”一并作废：它指着的节点马上就不在了
    private func releaseTree() {
        pendingDelete = nil
        selectedID = nil
        current = nil
        guard let old = root else { return }
        root = nil
        version += 1
        SpaceLensViewModel.deallocateOffMain(old)
    }

    /// 几十万个节点一个一个释放要好几百毫秒，不能卡着主线程：交给后台线程去放。
    /// 稍等一下再放——页面上的列表和方块图这时还拿着节点，等它们先撤掉，最后一个引用才落在后台线程上
    private static func deallocateOffMain(_ node: FSNode) {
        final class Holder: @unchecked Sendable {
            var node: FSNode?
            init(_ node: FSNode) { self.node = node }
        }
        let holder = Holder(node)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            holder.node = nil
            // 刚放掉的这一大片内存尽快还给系统，不留在进程里
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    /// 分析的正好是一整个外置盘 / 网络共享时，是哪一个
    var scannedVolume: VolumeInfo? {
        app.volumes.first { $0.mountPath == rootPath }
    }

    /// 未统计到的空间（系统数据、无权限目录等）
    var unaccountedBytes: Int64 {
        guard let root else { return 0 }
        if rootPath == SpaceLensViewModel.dataVolume { return max(0, app.disk.used - root.size) }
        // 外置盘：已用空间里没扫到的部分（别的用户的废纸篓、索引、文件系统自己占的）
        if let v = scannedVolume { return max(0, v.used - root.size) }
        return 0
    }

    /// 正在删除的那一项的名字（删大文件夹要好一会儿：期间不能再删别的、不能重新扫描）
    private(set) var deleting: String?

    func delete(_ node: FSNode, permanent: Bool) {
        // 节点得还在现在这棵树上：结果被释放、重新扫描过之后，它的上级已经不在了，拼出来的路径是残缺的
        guard deleting == nil, isLive(node) else { return }
        let path = Paths.canonical(node.path)
        let method: RemovalMethod = permanent ? .permanent : .trash
        // 扫描结果可能是很久以前的：那个位置已经不在了，或者从文件夹变成了文件（反过来也一样），就不能照旧删
        var st = stat()
        guard lstat(path, &st) == 0 else {
            node.detach()
            if selectedID == node.id { selectedID = nil }
            version += 1
            failureMessage = L("“\(node.displayName)”已经不在了，可能在扫描之后被移走或删除。")
            return
        }
        let isDirectoryNow = (st.st_mode & S_IFMT) == S_IFDIR
        guard isDirectoryNow == node.isContainer else {
            failureMessage = L("扫描之后“\(node.displayName)”已经变了，请重新扫描后再删除。")
            return
        }
        deleting = node.displayName
        Task {
            let report = await Task.detached(priority: .userInitiated) {
                Remover().remove(CleanTarget(path: path), method: method, origin: .user)
            }.value
            self.deleting = nil
            self.lastReport = report
            // 只有真的不在了才从图中移除，否则显示失败原因
            if !Paths.exists(path) {
                node.detach()
                if self.selectedID == node.id { self.selectedID = nil }
                self.version += 1
            }
            if !report.failures.isEmpty { self.failureMessage = report.failures.prefix(5).map { L("\(Paths.display($0.path))：\($0.reason)") }.joined(separator: "\n") }
            self.app.recordCleanup(module: AppSection.spaceLens.titleKey, report: report, items: 1)
        }
    }
}
