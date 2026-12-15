import Observation
import PomeloCore
import SwiftUI

// 重复文件、相似照片、大文件、项目清理共用的“删除”流程：
//   点按钮 → 确认框（DeleteRequest）→ 后台逐个处理：轮到谁就先核对它的扫描结果还作不作数（StaleCheck），
//   作数才删；期间页面变灰、底部显示进度和“停止”（DeleteProgress / DeletingBar）→ 结果页

// MARK: - 确认

/// 要用户确认的一次删除：删几个、多大、怎么删
struct DeleteRequest: Identifiable {
    enum Unit { case files, photos, directories }

    let id = UUID()
    let count: Int
    let bytes: Int64
    let method: RemovalMethod
    var unit: Unit = .files
    /// 换掉默认的那句说明（项目清理有自己的一段）
    var detail: String? = nil
    /// 追加在说明后面的提醒（例如“包含应用数据，删除可能影响应用”）
    var caution: String? = nil

    var title: Text {
        let size = ByteFormat.string(bytes)
        switch (method, unit) {
        case (.trash, .photos): return Text("把 \(count) 张照片（\(size)）移到废纸篓？")
        case (.trash, _): return Text("把 \(count) 个文件（\(size)）移到废纸篓？")
        case (.permanent, .directories): return Text("删除 \(count) 个目录（\(size)）？")
        case (.permanent, _): return Text("直接删除 \(count) 个文件（\(size)）？")
        }
    }

    var message: String {
        var lines: [String] = []
        if let detail {
            lines.append(detail)
        } else if method == .trash {
            lines.append(L("可以从废纸篓里放回原处；清空废纸篓后才会真正释放空间。"))
        } else {
            lines.append(L("文件不会进入废纸篓。若不确定，请改用“移到废纸篓”。"))
        }
        if let caution { lines.append(caution) }
        return lines.joined(separator: "\n")
    }
}

private struct DeleteConfirmation: ViewModifier {
    @Binding var request: DeleteRequest?
    let perform: (DeleteRequest) -> Void
    /// 关掉的那一瞬间 request 已经是 nil 了，标题还得是原来那句（否则收起动画里标题会闪成空白）
    @State private var last: DeleteRequest?

    func body(content: Content) -> some View {
        let shown = request ?? last
        content
            .onChange(of: request?.id) { if let request { last = request } }
            .confirmationDialog(shown?.title ?? Text(verbatim: ""),
                                isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
                                titleVisibility: .visible, presenting: shown) { r in
                switch (r.method, r.unit) {
                case (.trash, _): Button("移到废纸篓") { perform(r) }
                case (.permanent, .directories): Button("删除", role: .destructive) { perform(r) }
                case (.permanent, _): Button("直接删除，不可恢复", role: .destructive) { perform(r) }
                }
            } message: { r in
                Text(r.message)
            }
    }
}

extension View {
    /// 删除前的确认框，几个页面共用：移到废纸篓（能恢复）是普通措辞，直接删除是红色按钮
    func deleteConfirmation(_ request: Binding<DeleteRequest?>, perform: @escaping (DeleteRequest) -> Void) -> some View {
        modifier(DeleteConfirmation(request: request, perform: perform))
    }
}

// MARK: - 进度

/// 一次删除的进度。删除期间页面把底部操作栏换成 `DeletingBar`
@MainActor
@Observable
final class DeleteProgress {
    let method: RemovalMethod
    private(set) var total = 0
    private(set) var done = 0
    private(set) var stopping = false
    nonisolated let cancel = CancelToken()

    init(method: RemovalMethod) { self.method = method }

    func begin(total: Int) { self.total = total }
    func advance(to n: Int) { if n != done { done = n } }

    /// 停止：手头这一个做完（删到一半的大目录会就地停下），剩下的不动
    func stop() {
        stopping = true
        cancel.cancel()
    }
}

/// 删除期间的操作栏内容：转圈、“正在移到废纸篓… 3/20”、停止
struct DeletingBar: View {
    let progress: DeleteProgress

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            if progress.method == .trash {
                Text("正在移到废纸篓…")
            } else {
                Text("正在删除…")
            }
            if progress.total > 0 {
                Text(verbatim: "\(progress.done)/\(progress.total)").monospacedDigit().foregroundStyle(Theme.ink3)
            }
            Button("停止") { progress.stop() }
                .disabled(progress.stopping)
        }
        .font(.uiCallout)
    }
}

extension View {
    /// 删除期间：结果列表不能点（不能改勾选、不能再触发别的操作），并且变淡
    func lockedWhileDeleting(_ deleting: Bool) -> some View {
        disabled(deleting).opacity(deleting ? 0.55 : 1).animation(Motion.ease, value: deleting)
    }
}

// MARK: - 执行

enum DeleteFlow {
    typealias Step = StaleCheck.Step

    /// 核对并删除（StaleCheck.run：轮到谁才核对谁，核对完马上删），全程在后台线程上做，进度报给 `progress`。
    /// - Parameter total: 一共要处理几个条目（进度的分母）
    @MainActor
    static func run(_ progress: DeleteProgress, total: Int, steps: [Step]) async -> StaleCheck.Outcome {
        let method = progress.method
        let cancel = progress.cancel
        progress.begin(total: total)
        return await Task.detached(priority: .userInitiated) { () -> StaleCheck.Outcome in
            let throttle = Throttle(interval: 0.05)
            let outcome = StaleCheck.run(steps, method: method, cancel: cancel) { handled in
                if throttle.shouldFire() { onMain { progress.advance(to: handled) } }
            }
            let handled = outcome.handled
            onMain { progress.advance(to: handled) }
            return outcome
        }.value
    }
}

extension StaleCheck.Outcome {
    /// 结果页顶上的一句提醒：有条目因为扫描结果过期被跳过，或者中途停了
    func note(unit: DeleteRequest.Unit = .files) -> String? {
        var parts: [String] = []
        if plan.staleCount > 0 {
            parts.append(unit == .directories ? L("\(plan.staleCount) 个目录在扫描后有变化，已跳过。")
                                              : L("\(plan.staleCount) 个文件在扫描后有变化，已跳过。"))
        }
        if stopped { parts.append(L("已停止，剩下的没有处理。")) }
        return parts.isEmpty ? nil : parts.joined(separator: L10n.isEnglish ? " " : "")
    }
}
