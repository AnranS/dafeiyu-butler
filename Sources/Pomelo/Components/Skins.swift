import PomeloCore
import SwiftUI
import DafeiyuWidgetUI

// 形象主题：一整套配色（底色、文字、主题色）+ 头像 + 背景氛围，在设置 › 通用 › 外观 和侧边栏的调色盘里切换。
//   · 大肥鱼：海蓝色系，深色是深海、浅色是海雾白；头像是大肥鱼；背景是深海（光晕、光线、气泡）
//   · 奶蛙：奶黄色系，深色是夜里的荷塘、浅色是奶白；头像是网上流行的奶蛙表情包；背景是荷塘（荷叶、水波、萤火虫）
// 版式、控件、指标色（CPU 蓝、内存绿……）、语义色在两套主题里都一样，只换“皮”。

enum ThemeSkin: String, CaseIterable, Identifiable {
    case dafeiyu, naiwa
    var id: String { rawValue }

    var title: String {
        switch self {
        case .dafeiyu: return L("大肥鱼")
        case .naiwa: return L("奶蛙")
        }
    }

    /// 这个主题可选的主题色，第一个是默认
    var accents: [ThemeAccent] {
        switch self {
        case .dafeiyu: return [.whale, .deepSea, .mist, .peach, .caramel, .seaweed]
        case .naiwa: return [.frog, .butter, .angry, .calm, .thanos, .lotus]
        }
    }

    var defaultAccent: ThemeAccent { accents[0] }

    var palette: SkinPalette {
        switch self {
        case .dafeiyu: return .dafeiyu
        case .naiwa: return .naiwa
        }
    }

    /// 底色和文字的颜色对象（每个主题只建一次）
    var tokens: SkinTokens {
        switch self {
        case .dafeiyu: return SkinTokens.dafeiyu
        case .naiwa: return SkinTokens.naiwa
        }
    }

    /// 背景光晕的三种颜色（第一个跟着主题色走）
    var glows: [Color] {
        switch self {
        case .dafeiyu: return [Theme.accent, Theme.mist, Theme.seaweed]
        case .naiwa: return [Theme.accent, Theme.dyn(NaiwaPalette.butterPair), Theme.dyn(NaiwaPalette.lotus)]
        }
    }

    /// 当前形象主题（启动时从偏好读取；切换后整棵视图按新的 id 重建）
    nonisolated(unsafe) static var current: ThemeSkin = .dafeiyu
}

/// 一个形象主题的底色和文字（深色 / 浅色两档）
struct SkinPalette {
    let page, card, surface, surface2, raised, hover: DafeiyuPalette.Pair
    let ink, ink2, ink3, shadow: DafeiyuPalette.Pair

    static let dafeiyu = SkinPalette(page: DafeiyuPalette.page, card: DafeiyuPalette.card,
                                     surface: DafeiyuPalette.surface, surface2: DafeiyuPalette.surface2,
                                     raised: DafeiyuPalette.raised, hover: DafeiyuPalette.hover,
                                     ink: DafeiyuPalette.ink, ink2: DafeiyuPalette.ink2, ink3: DafeiyuPalette.ink3,
                                     shadow: DafeiyuPalette.shadow)

    static let naiwa = SkinPalette(page: NaiwaPalette.page, card: NaiwaPalette.card,
                                   surface: NaiwaPalette.surface, surface2: NaiwaPalette.surface2,
                                   raised: NaiwaPalette.raised, hover: NaiwaPalette.hover,
                                   ink: NaiwaPalette.ink, ink2: NaiwaPalette.ink2, ink3: NaiwaPalette.ink3,
                                   shadow: NaiwaPalette.shadow)
}

/// SkinPalette 换成随外观变化的 Color
struct SkinTokens {
    let page, page2, surface, surface2, raised, hover: Color
    let ink, ink2, ink3, ink4: Color

    init(_ p: SkinPalette) {
        page = Theme.dyn(p.page)
        page2 = Theme.dyn(p.card)
        surface = Theme.dyn(p.surface)
        surface2 = Theme.dyn(p.surface2)
        raised = Theme.dyn(p.raised)
        hover = Theme.dyn(p.hover)
        ink = Theme.dyn(p.ink)
        ink2 = Theme.dyn(p.ink2)
        ink3 = Theme.dyn(p.ink3)
        ink4 = Theme.dyn(p.ink, darkAlpha: 0.42, lightAlpha: 0.45)
    }

    static let dafeiyu = SkinTokens(.dafeiyu)
    static let naiwa = SkinTokens(.naiwa)
}
