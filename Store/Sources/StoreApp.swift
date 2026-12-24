import AppKit
import SwiftUI

func storeText(_ chinese: String, _ english: String) -> String {
    L10n.language == "en" ? english : chinese
}

#if !STORE_PREVIEW
@main
#endif
struct DafeiyuStoreApp: App {
    var body: some Scene {
        Window(storeText("大肥鱼管家", "Dafeiyu"), id: "files") {
            StoreWorkspace(session: StoreSession())
                .frame(minWidth: 780, minHeight: 520)
        }
        .defaultSize(width: 1040, height: 700)
        .windowResizability(.contentMinSize)
    }
}

// Keep the exact URL returned by the panel for the lifetime of this session.
// No bookmark is persisted and no access to the home folder is assumed.
private final class FolderAccess {
    let url: URL
    private let scoped: Bool

    init(_ url: URL) {
        self.url = url
        scoped = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
    }
}

enum StorePane: CaseIterable {
    case space, large, duplicates
    var title: String {
        switch self {
        case .space: return storeText("空间透镜", "Space Lens")
        case .large: return storeText("大文件", "Large Files")
        case .duplicates: return storeText("重复文件", "Duplicates")
        }
    }
}

@MainActor @Observable
final class StoreSession {
    private var folder: FolderAccess?
    var url: URL? { folder?.url }
    private(set) var result: StoreScanResult?
    private(set) var progress: StoreScanProgress?
    private var scanTask: Task<Void, Never>?
    private var scanID: UUID?
    var scanning: Bool { scanTask != nil }
    private(set) var cancelling = false
    private(set) var moving = false
    var busy: Bool { scanning || moving }
    var issue: String?
    var report: StoreTrashReport?
    var pane: StorePane = .space

    private(set) var selected: [String: Int64] = [:]
    private var duplicateIndex: [String: Int] = [:]
    private var selectedInGroup: [Int: Int] = [:]

    #if STORE_PREVIEW
    func analyzeSample(_ url: URL) {
        folder = FolderAccess(url)
        scan()
    }
    #endif

    func chooseFolder() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.prompt = storeText("分析文件夹", "Analyze Folder")
        panel.message = storeText("选择一个文件夹，分析其中的文件和子文件夹。", "Select one folder to analyze its files and subfolders.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = FolderAccess(url)
        report = nil
        pane = .space
        scan()
    }

    func scan() {
        guard let folder, !busy else { return }
        applyScan(nil)
        issue = nil
        let id = UUID()
        scanID = id
        scanTask = Task { [self] in
            defer {
                scanID = nil
                progress = nil
                cancelling = false
                scanTask = nil
            }
            do {
                let snapshot = try await StoreScanner.scan(root: folder.url) { [weak self] update in
                    Task { @MainActor in
                        if self?.scanID == id { self?.progress = update }
                    }
                }
                try Task.checkCancellation()
                applyScan(snapshot)
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    func cancel() {
        guard let scanTask else { return }
        cancelling = true
        scanTask.cancel()
    }

    func close() {
        cancel()
        folder = nil
        applyScan(nil)
        report = nil
    }

    func applyScan(_ snapshot: StoreScanResult?) {
        clearSelection()
        duplicateIndex.removeAll()
        result = snapshot
        guard let snapshot else { return }
        for (index, group) in snapshot.duplicates.enumerated() {
            for file in group.files { duplicateIndex[file.path] = index }
        }
    }

    func clearSelection() {
        selected = [:]
        selectedInGroup = [:]
    }

    // The same file can appear in both lists. The final copy is protected in
    // either view, and the scanner checks the group again before moving files.
    func mustKeep(_ path: String) -> Bool {
        guard selected[path] == nil, let i = duplicateIndex[path], let result else { return false }
        return selectedInGroup[i, default: 0] >= result.duplicates[i].files.count - 1
    }

    func setSelected(_ value: Bool, path: String) {
        guard !busy, let size = result?.allocatedBytes(for: path),
              value != (selected[path] != nil), !mustKeep(path) else { return }
        selected[path] = value ? size : nil
        if let i = duplicateIndex[path] { selectedInGroup[i, default: 0] += value ? 1 : -1 }
    }

    func moveToTrash() {
        guard let folder, let result, !busy, !selected.isEmpty else { return }
        let paths = Set(selected.keys)
        moving = true
        applyScan(nil)
        Task {
            do {
                let report = try await StoreScanner.trash(paths: paths, in: result)
                if self.folder === folder { self.report = report }
            } catch {
                if self.folder === folder { self.issue = error.localizedDescription }
            }
            moving = false
            if self.folder === folder, issue == nil { scan() }
        }
    }
}

struct StoreWorkspace: View {
    @State private var session: StoreSession
    @State private var reviewing = false
    @State private var showingFailures = false
    @State private var privacy = false

    init(session: StoreSession) {
        _session = State(initialValue: session)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let report = session.report {
                HStack {
                    let count = report.trashed.count
                    let failed = report.failures.count
                    Image(systemName: failed > 0 ? "exclamationmark.triangle" : "checkmark.circle.fill")
                        .foregroundStyle(failed > 0 ? Color.orange : .green)
                    Text(storeText("已将 \(count) 项移到废纸篓", "Moved \(count) to Trash"))
                    if failed > 0 {
                        Button(storeText("查看未移动的 \(failed) 项", "Review \(failed) skipped")) { showingFailures = true }
                    }
                    Spacer()
                    Button(storeText("关闭", "Dismiss"), systemImage: "xmark") { session.report = nil }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
                .padding(.horizontal, 20).padding(.vertical, 10)
                .background(.quaternary.opacity(0.45))
                Divider()
            }
            if session.busy {
                loading
            } else if let result = session.result {
                StoreResults(session: session, result: result)
                if !session.selected.isEmpty {
                    Divider()
                    HStack(spacing: 14) {
                        let count = session.selected.count
                        Text(storeText("已选 \(count) 项", "\(count) selected")).fontWeight(.medium)
                        let space = ByteFormat.string(session.selected.values.reduce(0, +))
                        Text(storeText("磁盘占用约 \(space)", "On disk ≈ \(space)")).foregroundStyle(.secondary)
                            .help(storeText("部分数据块可能共享，清空废纸篓后实际释放的空间可能更少。",
                                            "Shared blocks may reduce the space freed after emptying the Trash."))
                        Button(storeText("取消全选", "Deselect All")) { session.clearSelection() }.buttonStyle(.link)
                        Spacer()
                        Button(storeText("检查所选文件…", "Review Selection…"), systemImage: "checklist") {
                            reviewing = true
                        }.buttonStyle(.borderedProminent).controlSize(.large)
                    }
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .background(.bar)
                }
            } else {
                welcome
            }
        }
        .toolbar {
            ToolbarItemGroup {
                if session.url != nil {
                    Button(storeText("重新扫描", "Rescan"), systemImage: "arrow.clockwise") { session.scan() }
                        .keyboardShortcut("r").disabled(session.busy)
                    Button(storeText("选择文件夹…", "Choose Folder…"), systemImage: "folder.badge.plus") { session.chooseFolder() }
                        .keyboardShortcut("o").disabled(session.busy)
                }
                Button(storeText("隐私与支持", "Privacy & Support"), systemImage: "hand.raised") { privacy = true }
                    .help(storeText("隐私与支持", "Privacy & Support"))
            }
        }
        .sheet(isPresented: $privacy) {
            VStack(alignment: .leading, spacing: 18) {
                Label(storeText("大肥鱼管家 · 隐私与支持", "Dafeiyu · Privacy & Support"), systemImage: "hand.raised")
                    .font(.title2.bold())
                Text(storeText(
                    "商店版只处理你在系统对话框中选择的文件夹及其子文件夹。文件内容和分析结果只在这台 Mac 上处理。应用不联网，不收集或上传个人数据，也不跟踪你的活动。",
                    "The App Store edition processes only the folder you select and its subfolders. Your files and scan results stay on this Mac. The app makes no network requests, collects no personal data and does not track you."
                ))
                Text(storeText(
                    "关闭窗口后不会保存目录授权。只有你勾选并确认的文件才会移到废纸篓。如需恢复，请在访达的废纸篓中选中文件并选择“放回原处”。",
                    "Folder access is not saved when you close the window. Only files you select and confirm are moved to Trash. To restore a file, select it in the Finder Trash and choose Put Back."
                ))
                HStack {
                    Link(storeText("在浏览器中打开 GitHub 支持页面", "Open GitHub support in your browser"),
                         destination: URL(string: "https://github.com/AnranS/dafeiyu-butler/issues")!)
                    Spacer()
                    Button(storeText("完成", "Done")) { privacy = false }.keyboardShortcut(.defaultAction)
                }
            }
            .lineSpacing(3).padding(26).frame(width: 480)
        }
        .sheet(isPresented: $reviewing) {
            StoreFileReview(paths: session.selected.keys.sorted(), failures: nil) {
                reviewing = false
                session.moveToTrash()
            }
        }
        .sheet(isPresented: $showingFailures) {
            if let failures = session.report?.failures {
                StoreFileReview(paths: failures.keys.sorted(), failures: failures, confirm: nil)
            }
        }
        .onDisappear { session.close() }
    }

    private var welcome: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().scaledToFit().frame(width: 112, height: 112)
            Text(session.url?.lastPathComponent ?? storeText("看看空间用在了哪里", "Explore your storage"))
                .font(.largeTitle.bold()).lineLimit(1).truncationMode(.middle)
            if let issue = session.issue {
                Text(issue).foregroundStyle(.secondary).textSelection(.enabled)
            } else if session.url != nil {
                Text(storeText("扫描已取消", "Scan cancelled")).foregroundStyle(.secondary)
            } else {
                Text(storeText("查看文件夹的空间分布，找出大文件和内容相同的副本。", "See which folders take up space and find large or duplicate files."))
                    .foregroundStyle(.secondary)
            }
            HStack {
                if session.url != nil {
                    Button(storeText("重新扫描", "Rescan")) { session.scan() }.keyboardShortcut(.defaultAction)
                }
                Button(storeText("选择文件夹…", "Choose Folder…"), systemImage: "folder") { session.chooseFolder() }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.large).padding(.top, 12)
            Label(storeText("仅在本机分析你选择的文件夹", "Only the folder you choose is analyzed, on this Mac."),
                  systemImage: "lock").font(.callout).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center).frame(maxWidth: 550)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var loading: some View {
        VStack(spacing: 16) {
            let progress = session.progress
            Image(systemName: session.moving ? "trash" : "folder.fill")
                .font(.system(size: 52)).foregroundStyle(.tint)
            Text(session.url?.lastPathComponent ?? "").font(.title2.bold()).lineLimit(1).truncationMode(.middle)
            if session.moving {
                ProgressView(storeText("正在检查所选文件并移到废纸篓…", "Checking files and moving them to Trash…"))
            } else {
                ProgressView(value: progress?.fraction).progressViewStyle(.linear)
                Text(progress?.phase ?? storeText("正在扫描文件夹…", "Scanning folder…"))
                    .lineLimit(1).truncationMode(.middle)
                if let progress {
                    let detail = progress.fraction == nil ? ByteFormat.string(progress.bytes)
                        : storeText("已读取 ", "Read ") + ByteFormat.string(progress.comparedBytes)
                    Text(storeText("\(progress.files) 个文件", "Files scanned · \(progress.files)") + "   ·   " + detail)
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                Button(session.cancelling ? storeText("正在取消…", "Cancelling…") : storeText("取消扫描", "Cancel Scan")) {
                    session.cancel()
                }.disabled(session.cancelling).keyboardShortcut(.cancelAction)
            }
        }
        .frame(width: 400).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
