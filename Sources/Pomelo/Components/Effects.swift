import AppKit
import SwiftUI

// 页面与卡片的底色，以及旧的 studioCard / TrackedLabel 接口。
// 视觉统一到 UI Moments 的卡片规范（见 Theme.swift / Moments.swift）。

extension Color {
    /// 页面画布 #0B0B0C
    static var studioCanvas: Color { Theme.page }
    /// 卡片底色 #111113
    static var studioCard: Color { Theme.page2 }
}

private struct StudioCard: ViewModifier {
    var cornerRadius: CGFloat
    var index: Int?

    func body(content: Content) -> some View {
        content
            .momentCard(cornerRadius: cornerRadius)
            .overlay(alignment: .topTrailing) {
                if let index {
                    Text(String(format: "%02d", index))
                        .font(.geistMono(10.5, .medium))
                        .foregroundStyle(Theme.ink4)
                        .padding(.top, 13)
                        .padding(.trailing, 14)
                }
            }
    }
}

extension View {
    /// ui-moments 卡片；index 会在右上角显示 “01” 这样的等宽编号
    func studioCard(cornerRadius: CGFloat = 16, index: Int? = nil) -> some View {
        modifier(StudioCard(cornerRadius: cornerRadius, index: index))
    }

    /// 全局统一：外观（深色 / 浅色 / 跟随系统）、Geist 字体、胶囊按钮、墨滴开关、列表不画系统底色
    func momentsAppearance(_ scheme: ColorScheme? = .dark) -> some View {
        self
            .preferredColorScheme(scheme)
            .font(.uiBody)
            .foregroundStyle(Theme.ink)
            .tint(Theme.accent)
            .scrollContentBackground(.hidden)
            .buttonStyle(StudioButtonStyle())
            .toggleStyle(InkToggleStyle())
    }
}

/// 字距拉开的小号大写标签（等同 Eyebrow）
struct TrackedLabel: View {
    let text: String
    var body: some View { Eyebrow(text: text) }
}
