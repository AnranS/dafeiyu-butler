import SwiftUI

// 页面上的一句话提示（“已写入 env.sh…”“没能结束：…”）。
// 以前放在滚动区域的最上面：列表滚到下面时点了“结束”“设为壁纸”，失败的提示在看不见的地方，像是点了没反应。
// 现在统一钉在滚动区域的上方，不跟着内容滚；失败用警示的样子，和“已完成”的说明分得开。

/// 提示的两种样子：普通说明（已复制、已写入…）和失败 / 没成（没写进去、没能结束…）
enum NoticeKind {
    case info, failure
}

/// 一条提示：圆角卡片，左边图标，右边关闭
struct NoticeBanner: View {
    let text: String
    var kind: NoticeKind = .info
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: kind == .failure ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(kind == .failure ? Theme.warn : Theme.accent)
                .accessibilityHidden(true)
            Text(text).font(.uiCallout).foregroundStyle(kind == .failure ? Theme.ink : Theme.ink2).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) {
                Image(systemName: "xmark").padding(4).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(Theme.ink3)
            .padding(-4)
            .help("关闭")
            .accessibilityLabel("关闭")
        }
        .padding(14)
        .studioCard(cornerRadius: 14)
        .overlay {
            if kind == .failure {
                RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.warn.opacity(0.55), lineWidth: 1)
            }
        }
        // 读屏：提示一出现（或换了一句）就念出来，不用自己去找
        .onAppear { announce(text) }
        .onChange(of: text) { _, new in announce(new) }
    }

    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
}

private struct PinnedNotice: ViewModifier {
    let text: String?
    let kind: NoticeKind
    let spacing: CGFloat
    let dismiss: () -> Void

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            if let text {
                NoticeBanner(text: text, kind: kind, dismiss: dismiss)
                    .padding(.horizontal, 24)
                    .padding(.bottom, spacing)
                    .transition(.opacity)
            }
            content
        }
        .animation(Motion.ease, value: text)
    }
}

extension View {
    /// 把提示钉在这块内容（一般是页面的滚动区域）的上方：内容滚到哪里，提示都在眼前。
    /// - Parameter spacing: 提示和下面滚动区域之间的空隙（内容滚上来时不会贴着提示的下边）
    func pinnedNotice(_ text: String?, kind: NoticeKind = .info, spacing: CGFloat = 8, dismiss: @escaping () -> Void) -> some View {
        modifier(PinnedNotice(text: text, kind: kind, spacing: spacing, dismiss: dismiss))
    }
}
