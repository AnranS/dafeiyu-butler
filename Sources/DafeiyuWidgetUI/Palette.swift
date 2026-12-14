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

// 奶蛙配色：奶黄的胖青蛙（奶黄身子、奶白肚皮、浅绿大眼睛、棕色手脚、粉舌头）。
//   深色外观是夜里的荷塘（墨绿底、奶白字），浅色外观是奶白（奶油底、深橄榄棕字）。
//   形象主题选“奶蛙”时 App 用这一套（见 Skins.swift）。

public enum NaiwaPalette {
    // MARK: 形象原色

    /// 奶黄：身子
    public static let butter: UInt32 = 0xF1DE95
    /// 奶黄的暗部
    public static let butterShade: UInt32 = 0xD8BC6A
    /// 奶白：肚皮
    public static let milk: UInt32 = 0xFBF4DA
    /// 蛙眼绿：虹膜
    public static let eye: UInt32 = 0xA9D57F
    /// 虹膜的外圈
    public static let eyeRim: UInt32 = 0x6F9F4A
    /// 瞳孔、嘴
    public static let pupil: UInt32 = 0x1E1A12
    /// 手脚的棕色
    public static let limb: UInt32 = 0x76603D
    /// 粉舌头
    public static let tongue: UInt32 = 0xF08BA1

    // MARK: 主题色（深色外观亮一点、浅色外观深一点，白字放在上面也看得清）

    /// 蛙绿（默认）
    public static let frog = DafeiyuPalette.Pair(0xA6DA7C, 0x4A8A2A)
    /// 奶黄
    public static let butterPair = DafeiyuPalette.Pair(0xF2D67A, 0xA27510)
    /// 粉舌
    public static let tonguePair = DafeiyuPalette.Pair(0xF59AB0, 0xC4466B)
    /// 荷叶
    public static let lotus = DafeiyuPalette.Pair(0x74D3A4, 0x14805A)
    /// 池水
    public static let pond = DafeiyuPalette.Pair(0x80C8E6, 0x1F7AA3)
    /// 泥巴
    public static let mud = DafeiyuPalette.Pair(0xD6B88C, 0x8A6234)
    /// 荷叶（背景里漂着的叶子、头像的底）
    public static let leaf = DafeiyuPalette.Pair(0x3E6334, 0x8CC56A)
    public static let leafDeep = DafeiyuPalette.Pair(0x253D20, 0x5E9A46)
    /// 荷叶的叶脉（深色外观比叶子亮，浅色外观比叶子深）
    public static let vein = DafeiyuPalette.Pair(0x7DB65A, 0x5E9A46)

    // MARK: 底色与文字

    /// 页面底色：深色是夜里的荷塘，浅色是奶白
    public static let page = DafeiyuPalette.Pair(0x0C110B, 0xF9F4E2)
    public static let card = DafeiyuPalette.Pair(0x131A11, 0xFFFDF4)
    public static let surface = DafeiyuPalette.Pair(0x182116, 0xF5EFDB)
    public static let surface2 = DafeiyuPalette.Pair(0x232E1F, 0xEAE2C5)
    public static let raised = DafeiyuPalette.Pair(0x1F291B, 0xFFFFFF)
    public static let hover = DafeiyuPalette.Pair(0x1A2317, 0xF0E9D1)
    /// 文字：深色外观用奶白，浅色外观用深橄榄棕，不用纯黑
    public static let ink = DafeiyuPalette.Pair(0xF6F0D6, 0x2D2915)
    public static let ink2 = DafeiyuPalette.Pair(0xDAD6B6, 0x4B452E)
    public static let ink3 = DafeiyuPalette.Pair(0xA4A68A, 0x7B7457)
    /// 投影：浅色外观带一点暖棕
    public static let shadow = DafeiyuPalette.Pair(0x000000, 0x4A3A10)
}
