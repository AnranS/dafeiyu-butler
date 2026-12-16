import PomeloCore
import SwiftUI

/// 侧边栏底部的“正在执行…”提示条：开发工具的命令转到后台以后，在任何页面都看得到它还在跑、跑完是成是败，
/// 点一下重新打开控制台。没有后台任务时不占地方。
///
/// 最多两行：上面是刚结束、结果还没看过的任务（成功的 8 秒后自己收起，失败的留到点开看过为止），
/// 下面是正在执行的任务（后面还有排队的会写上个数）。
struct RunningTasksChip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let center = model.tasks
        let active = center.running
        let finished = center.unseenFinished
        // 没有在跑的、也没有没看过的结果：什么都不画（不占高度，外面的 VStack 也不会多出间距）
        if active != nil || finished != nil {
            VStack(alignment: .leading, spacing: 0) {
                if let finished {
                    row(finished, status: finishedStatus(finished)) { center.show(finished) }
                        // 控制台开着的时候不计时（结果正列在控制台的“其他任务”里），关上以后重新数 8 秒
                        .task(id: "\(finished.id)|\(center.showConsole)") {
                            guard finished.state == .succeeded, !center.showConsole else { return }
                            try? await Task.sleep(for: .seconds(8))
                            if !Task.isCancelled { center.acknowledge(finished) }
                        }
                }
                if active != nil, finished != nil {
                    Divider().overlay(Theme.line).padding(.horizontal, 10)
                }
                if let active {
                    row(active, status: center.queued.isEmpty ? L("正在执行…") : L("正在执行 · 还有 \(center.queued.count) 个排队")) {
                        center.show(active)
                    }
                }
            }
            .background(Theme.overlay(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        }
    }

    private func finishedStatus(_ task: DevTaskCenter.TaskRun) -> String {
        switch task.state {
        // 这里只有 200pt 宽，退出码留给控制台去写
        case .failed: return L("失败 · 点开看输出")
        case .cancelled: return L("已取消")
        default: return L("完成 · 点开看输出")
        }
    }

    private func row(_ task: DevTaskCenter.TaskRun, status: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                TaskStateIcon(state: task.state, spinner: .mini).font(.system(size: 12)).frame(width: 14, height: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(task.title).font(.geist(11.5, .medium)).foregroundStyle(Theme.textPrimary)
                        .lineLimit(1).truncationMode(.middle)
                    Text(status).font(.geist(10.5)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(Theme.ink4)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("点开看这个任务的输出")
        .accessibilityLabel(L("\(task.title)：\(status)"))
    }
}
