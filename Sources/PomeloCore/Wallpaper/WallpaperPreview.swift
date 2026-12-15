import CoreGraphics
import Foundation

/// 放大预览时下载的原图：放在缓存里（~/Library/Caches/Dafeiyu/WallpaperPreviews），
/// 之后设为壁纸、保存到“图片”时直接挪过去用，不再下载一遍。只留最近几张。
public enum WallpaperPreviewCache {
    public static var directory: String { Brand.cache("WallpaperPreviews") }
    /// 最多留几张（一张 4K 原图几 MB 到二十几 MB）
    public static let limit = 8

    /// 文件名：fileStem.扩展名（同一张图只留一份）
    public static func fileName(for item: WallpaperItem, ext: String) -> String { "\(item.fileStem).\(ext)" }

    /// 某张图预览时下载好的原图
    public static func existingFile(for item: WallpaperItem, in dir: String = directory) -> String? {
        ["jpg", "png"].lazy
            .map { Paths.join(dir, fileName(for: item, ext: $0)) }
            .first { FileManager.default.fileExists(atPath: $0) }
    }

    /// 只留最新的 limit 张（按修改时间）：keeping 里的不删，子文件夹和隐藏文件不碰。返回删掉的路径
    @discardableResult
    public static func prune(in dir: String = directory, limit: Int = limit, keeping: Set<String> = []) -> [String] {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { !$0.hasPrefix(".") }
            .map { Paths.join(dir, $0) }
            .filter { path in
                var isDir: ObjCBool = false
                return !keeping.contains(path) && fm.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue
            }
            .sorted { modified($0) > modified($1) }
        let room = max(0, limit - keeping.count)
        guard files.count > room else { return [] }
        let doomed = Array(files.dropFirst(room))
        for path in doomed { try? fm.removeItem(atPath: path) }
        return doomed
    }

    private static func modified(_ path: String) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date) ?? .distantPast
    }
}

/// 放大预览的尺寸：大图缩到多大、“适合窗口”的比例、双击放大到多少
public enum WallpaperZoom {
    /// 大图的像素尺寸：长边超过 maxPixel 的等比缩小（只缩不放）
    public static func cappedSize(width: Int, height: Int, maxPixel: Int) -> CGSize {
        guard width > 0, height > 0, maxPixel > 0 else { return .zero }
        let s = min(1, Double(maxPixel) / Double(max(width, height)))
        return CGSize(width: (Double(width) * s).rounded(), height: (Double(height) * s).rounded())
    }

    /// 整张图放进 container 的缩放比例
    public static func fitScale(content: CGSize, container: CGSize) -> CGFloat {
        guard content.width > 0, content.height > 0, container.width > 0, container.height > 0 else { return 1 }
        return min(container.width / content.width, container.height / content.height)
    }

    /// 双击放大到多少：原图一个像素对屏幕一个像素（1），这样比“适合窗口”大不到一倍时就放大到两倍；不超过 maxScale
    public static func zoomInScale(fit: CGFloat, maxScale: CGFloat) -> CGFloat {
        min(maxScale, max(1, fit * 2))
    }
}

extension Array where Element == WallpaperItem {
    /// 左右切换：id 那张往前 / 往后 step 张（越界、找不到返回 nil）
    public func neighbor(of id: String, step: Int) -> WallpaperItem? {
        guard let i = firstIndex(where: { $0.id == id }), indices.contains(i + step) else { return nil }
        return self[i + step]
    }
}
