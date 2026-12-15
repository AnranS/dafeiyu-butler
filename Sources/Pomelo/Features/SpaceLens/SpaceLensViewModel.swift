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
        phase = .scanning
        progress = nil
        let target = rootPath
        let start = Date()
        Task {
            let node = await Task.detached(priority: .userInitiated) {
                TreeScanner.scan(root: target, cancel: token) { p in
                    onMain { [weak self] in
                        guard let self, self.phase == .scanning else { return }
                        self.progress = p
                    }
                }
            }.value
            guard !token.isCancelled else { return }
            self.root = node
            self.current = node
            self.selectedID = nil
            self.scanDuration = Date().timeIntervalSince(start)
            self.phase = .ready
        }
    }

    func cancelScan() {
        cancel.cancel()
        phase = root == nil ? .idle : .ready
    }

    func open(_ node: FSNode) {
        guard node.isContainer else {
            selectedID = node.id
            return
        }
        current = node
        selectedID = nil
    }

    func up() {
        if let p = current?.parent { current = p; selectedID = nil }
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
        guard deleting == nil else { return }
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
