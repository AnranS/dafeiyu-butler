import SwiftUI

// 大肥鱼配色：海蓝色系。从官方形象（Resources/Icon/dafeiyu.png）的蓝色头发、鲸鱼发夹取色，往海水的青蓝偏一点；
//   深色外观是深海，浅色外观是海雾白；另有珊瑚、沙滩、海藻几种点缀色。
// App 的主题（Theme.swift）和桌面小组件共用这一份。

public enum DafeiyuPalette {
    // MARK: 形象原色（取色结果）

    /// 鲸蓝：头发的主色
    public static let hair: UInt32 = 0x6E92CF
    /// 头发的暗部 / 鲸鱼耳朵
    public static let hairDeep: UInt32 = 0x4A74B6
    /// 藏青：发带、描边、眼睛
    public static let navy: UInt32 = 0x313D62
    /// 海雾蓝：鲸鱼发夹、耳朵上的斑点
    public static let mist: UInt32 = 0xAED5F5
    /// 米白：画面背景
    public static let cream: UInt32 = 0xFBF6EC
    /// 米饭白
    public static let rice: UInt32 = 0xFFFDF8
    /// 蜜桃：皮肤
    public static let peach: UInt32 = 0xFCE4CC
    /// 焦糖：筷子
    public static let caramel: UInt32 = 0xA86A3A

    // MARK: 界面用的两档（深色外观用亮一点的，浅色外观用深一点的，保证文字对比度）

    public struct Pair: Sendable {
        public let dark: UInt32
        public let light: UInt32
        public init(_ dark: UInt32, _ light: UInt32) {
            self.dark = dark
            self.light = light
        }
    }

    /// 海蓝（默认主题色）：头发的蓝往海水的青蓝偏一点
    public static let whale = Pair(0x5AAEF5, 0x1A6FC6)
    /// 深海
    public static let deepSea = Pair(0x7E9FE6, 0x1F3F7E)
    /// 海雾：鲸鱼发夹的浅青蓝
    public static let mistBlue = Pair(0x7FD8F5, 0x0B86B4)
    /// 珊瑚
    public static let peachy = Pair(0xF7A08A, 0xD0583F)
    /// 沙滩
    public static let caramelPair = Pair(0xE2BE8A, 0xA4692E)
    /// 海藻绿
    public static let seaweed = Pair(0x5FD9C2, 0x0B8A76)

    // MARK: 底色与文字（海蓝色系）

    /// 页面底色：深色是深海，浅色是带一点海蓝的雾白
    public static let page = Pair(0x06101C, 0xECF3FA)
    /// 卡片
    public static let card = Pair(0x0C1828, 0xFAFCFF)
    public static let surface = Pair(0x112034, 0xF2F7FC)
    public static let surface2 = Pair(0x1A2C45, 0xDFE9F4)
    public static let raised = Pair(0x172940, 0xFFFFFF)
    public static let hover = Pair(0x132337, 0xE6EFF8)
    /// 文字：浅色外观用深海蓝墨色，不用纯黑
    public static let ink = Pair(0xF0F6FD, 0x0E2440)
    public static let ink2 = Pair(0xCAD9EB, 0x2C4561)
    public static let ink3 = Pair(0x95AAC3, 0x5A6E88)
    /// 投影：浅色外观带一点海蓝
    public static let shadow = Pair(0x000000, 0x0E2A4C)
}

public extension Color {
    /// 十六进制颜色（sRGB）
    init(dfyHex hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }

    /// 按当前外观取一档
    init(_ pair: DafeiyuPalette.Pair, _ scheme: ColorScheme, alpha: Double = 1) {
        self.init(dfyHex: scheme == .dark ? pair.dark : pair.light, alpha: alpha)
    }
}

// 奶蛙配色：取自奶家人的“奶节生态”设计（把常用 App 图标奶蛙化：黑色圆角底 + 亮奶黄的 3D 身子 + 绿色凸眼，
//   横幅用奶黄→嫩绿、奶黄→奶橙的渐变，“奶条”是奶条黄底）和《奶蛙学》教材（奶油色纸张）。
//   奶蛙本身：黄色梨形身体、浅奶色腹区、绿色凸眼、褐色手足；表情包里还有换身体颜色的“模式”（愤怒红、平静蓝、粉色型……）。
//   深色外观是“奶节黑”（近纯黑底、奶白字），浅色外观是“奶油白”（奶油纸色底、深棕黑字）。
//   形象主题选“奶蛙”时 App 用这一套（见 Skins.swift）。

public enum NaiwaPalette {
    // MARK: 形象原色（从奶节生态的图标和表情包取色）

    /// 奶条黄：“奶条”标识的底色，奶节生态里最亮的那个黄
    public static let naitiao: UInt32 = 0xFCC811
    /// 奶黄：3D 奶蛙的身子
    public static let body: UInt32 = 0xFDD762
    /// 奶橙：“今日奶条”横幅底部的橙
    public static let orange: UInt32 = 0xEE9F15
    /// 嫩绿：横幅里奶黄过渡到的那个绿
    public static let sprout: UInt32 = 0xBDDC97
    /// 浅奶色：肚皮
    public static let belly: UInt32 = 0xF6E6B5
    /// 蛙眼绿：眼圈
    public static let eye: UInt32 = 0xA8D86E
    /// 瞳孔
    public static let pupil: UInt32 = 0x111110
    /// 庆祝时冒的爱心
    public static let heart: UInt32 = 0xF06A9B

    // MARK: 主题色（按钮上一律用深色字，和黑底黄蛙的图标一个意思；浅色外观的档位也保证深色字看得清）

    /// 奶条黄（默认）
    public static let yellow = DafeiyuPalette.Pair(0xFFD43B, 0xF5BC0A)
    /// 蛙眼绿
    public static let frog = DafeiyuPalette.Pair(0xB5E36A, 0x7CC23A)
    /// 奶橙
    public static let orangePair = DafeiyuPalette.Pair(0xFFB02E, 0xEE9F15)
    /// 粉奶（粉色型奶蛙）
    public static let pink = DafeiyuPalette.Pair(0xFF9EC4, 0xF06A9B)
    /// 平静蓝（平静模式）
    public static let calm = DafeiyuPalette.Pair(0x6EC8FF, 0x2E9BE8)
    /// 愤怒红（愤怒模式）
    public static let angry = DafeiyuPalette.Pair(0xFF7A6B, 0xF0503C)
    /// 主题色上的字：深棕黑
    public static let onAccent = DafeiyuPalette.Pair(0x1C1505, 0x1C1505)
    /// 头像的圆角底：深色外观是奶节图标那样的黑，浅色外观是白
    public static let tile = DafeiyuPalette.Pair(0x23221E, 0xFFFFFF)
    public static let tileDeep = DafeiyuPalette.Pair(0x0C0C0B, 0xF4ECD6)

    // MARK: 底色与文字

    /// 页面底色：深色是奶节黑，浅色是奶油纸色
    public static let page = DafeiyuPalette.Pair(0x0B0B0A, 0xFBF6E9)
    public static let card = DafeiyuPalette.Pair(0x141412, 0xFFFDF7)
    public static let surface = DafeiyuPalette.Pair(0x1A1916, 0xF7F0DC)
    public static let surface2 = DafeiyuPalette.Pair(0x26241F, 0xEFE4C4)
    public static let raised = DafeiyuPalette.Pair(0x201F1B, 0xFFFFFF)
    public static let hover = DafeiyuPalette.Pair(0x181714, 0xF5EDD5)
    /// 文字：深色外观用奶白，浅色外观用深棕黑，不用纯黑
    public static let ink = DafeiyuPalette.Pair(0xFFF7E0, 0x231C0D)
    public static let ink2 = DafeiyuPalette.Pair(0xE9DFC4, 0x4A3F28)
    public static let ink3 = DafeiyuPalette.Pair(0xA8A08A, 0x7E735A)
    /// 投影：浅色外观带一点暖棕
    public static let shadow = DafeiyuPalette.Pair(0x000000, 0x5A4410)
}
