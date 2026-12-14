import PomeloCore
import SwiftUI
import DafeiyuWidgetUI

// 形象主题：一整套配色（底色、文字、主题色）+ 头像 + 背景氛围，在设置 › 通用 › 外观 和侧边栏的调色盘里切换。
//   · 大肥鱼：海蓝色系，深色是深海、浅色是海雾白；头像是大肥鱼；背景是深海（光晕、光线、气泡）
//   · 奶蛙：取自奶家人的奶节生态设计，深色是奶节黑、浅色是奶油白，主题色默认奶条黄；头像是网上流行的奶蛙表情包；
//     背景是奶节氛围（奶黄 / 奶橙 / 嫩绿的光晕、上浮的奶泡，深色下暗处偶尔睁开的绿眼睛）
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
        case .naiwa: return [.naiYellow, .frog, .naiOrange, .naiPink, .calm, .angry]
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
        case .naiwa: return [Theme.accent, Theme.dyn(NaiwaPalette.orangePair), Theme.dyn(0xBDDC97, 0x9CCB6A)]
        }
    }

    /// 界面里显示的 App 名字：侧边栏、菜单栏面板、退出菜单、启动器、主窗口标题……
    /// 系统设置、访达、程序坞里的名字是 App 包自带的“大肥鱼管家”（改不了），所以引导去系统设置授权的文字不跟着换
    var appName: String {
        switch self {
        case .dafeiyu: return Brand.name
        case .naiwa: return L10n.isEnglish ? Self.naiwaEnglishName : Self.naiwaChineseName
        }
    }

    /// 另一种语言的名字（侧边栏标题下面那一行）
    var appOtherName: String {
        switch self {
        case .dafeiyu: return Brand.otherName
        case .naiwa: return L10n.isEnglish ? Self.naiwaChineseName : Self.naiwaEnglishName
        }
    }

    static let naiwaChineseName = "奶蛙管家"  // l10n:keep
    static let naiwaEnglishName = "Naiwa"

    /// 窗口底的不透明度：大肥鱼是“深海里的玻璃”，多透一点桌面；
    /// 奶蛙学奶节图标那种干净的奶节黑 / 奶油白底，压得更实，桌面颜色不往上泛
    func backdropDim(_ dim: Double) -> Double {
        switch self {
        case .dafeiyu: return dim
        case .naiwa: return dim + (1 - dim) * 0.5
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
