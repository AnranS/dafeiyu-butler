import CoreGraphics
import Foundation

/// 一块显示器在壁纸页里要用到的几样（从 NSScreen 读出来；单独拿出来方便测）
public struct WallpaperDisplay: Hashable, Sendable {
    /// 屏幕编号（NSScreenNumber）：“设到”选了这一块时记的就是它
    public var key: String
    /// 型号名，例如 HP 727pk
    public var name: String
    /// 主屏：带菜单栏的那块（NSScreen.screens 的第一块）
    public var isMain: Bool
    /// 在全局坐标里的位置和大小（点；原点在主屏左下角，y 往上）。转过 90° 的显示器这里就是竖的
    public var frame: CGRect

    public init(key: String, name: String, isMain: Bool, frame: CGRect) {
        self.key = key
        self.name = name
        self.isMain = isMain
        self.frame = frame
    }

    /// 竖着放（高比宽大）的显示器用竖屏壁纸
    public var orientation: WallpaperOrientation { frame.height > frame.width ? .portrait : .landscape }
}

/// 同一个朝向的几块屏幕：换一张、自动换、跟着主题换时每组挑一张
public struct WallpaperDisplayGroup: Equatable, Sendable {
    public var orientation: WallpaperOrientation
    public var displays: [WallpaperDisplay]

    public init(orientation: WallpaperOrientation, displays: [WallpaperDisplay]) {
        self.orientation = orientation
        self.displays = displays
    }
}

/// 多块显示器时，壁纸设到哪几块。“设到”的选择是 all（所有显示器）或某一块的 key
public enum WallpaperDisplays {
    public static let all = "all"

    /// 主屏在前，副屏从左到右（同一列从上到下）
    public static func ordered(_ displays: [WallpaperDisplay]) -> [WallpaperDisplay] {
        displays.sorted { a, b in
            if a.isMain != b.isMain { return a.isMain }
            if a.frame.minX != b.frame.minX { return a.frame.minX < b.frame.minX }
            return a.frame.maxY > b.frame.maxY
        }
    }

    /// 第几块副屏（从 1 数，按 ordered 的顺序）；主屏、只有一块副屏时为 nil（就叫“副屏”）
    public static func secondaryIndex(of key: String, in displays: [WallpaperDisplay]) -> Int? {
        let secondaries = ordered(displays).filter { !$0.isMain }
        guard secondaries.count > 1, let i = secondaries.firstIndex(where: { $0.key == key }) else { return nil }
        return i + 1
    }

    /// 选中的屏幕：选了某一块就那一块；选的是所有显示器，或者选的那块已经拔掉了，就是全部
    public static func selected(_ selection: String, in displays: [WallpaperDisplay]) -> [WallpaperDisplay] {
        if selection != all, let d = displays.first(where: { $0.key == selection }) { return [d] }
        return ordered(displays)
    }

    /// 一张图（朝向 o）设到哪几块屏幕：
    /// - 选了某一块：就那一块，不管横竖（自己挑的照做，页面上另有提示）；
    /// - 所有显示器：横图设到横着的屏幕、竖图设到竖着的屏幕。一块朝向一样的都没有（比如只有横屏却挑了竖图）就全设，和以前一样
    public static func targets(for o: WallpaperOrientation, selection: String, in displays: [WallpaperDisplay]) -> [WallpaperDisplay] {
        let chosen = selected(selection, in: displays)
        guard chosen.count > 1 else { return chosen }
        let same = chosen.filter { $0.orientation == o }
        return same.isEmpty ? chosen : same
    }

    /// 要设的屏幕按朝向分组，主屏所在的那组在前。只有一种朝向时就一组
    public static func groups(selection: String, in displays: [WallpaperDisplay]) -> [WallpaperDisplayGroup] {
        var out: [WallpaperDisplayGroup] = []
        for d in selected(selection, in: displays) {
            if let i = out.firstIndex(where: { $0.orientation == d.orientation }) {
                out[i].displays.append(d)
            } else {
                out.append(WallpaperDisplayGroup(orientation: d.orientation, displays: [d]))
            }
        }
        return out
    }

    /// 壁纸页上画屏幕排布用：把所有屏幕按真实位置缩进 size 里（y 翻成往下），返回每块的方框，和 displays 一一对应
    public static func layout(_ displays: [WallpaperDisplay], in size: CGSize, padding: CGFloat = 0) -> [CGRect] {
        guard let first = displays.first else { return [] }
        let bounds = displays.dropFirst().reduce(first.frame) { $0.union($1.frame) }
        let room = CGSize(width: max(1, size.width - padding * 2), height: max(1, size.height - padding * 2))
        guard bounds.width > 0, bounds.height > 0 else { return displays.map { _ in .zero } }
        let s = min(room.width / bounds.width, room.height / bounds.height)
        let ox = (size.width - bounds.width * s) / 2, oy = (size.height - bounds.height * s) / 2
        return displays.map { d in
            CGRect(x: ox + (d.frame.minX - bounds.minX) * s,
                   y: oy + (bounds.maxY - d.frame.maxY) * s,
                   width: d.frame.width * s, height: d.frame.height * s)
        }
    }
}
