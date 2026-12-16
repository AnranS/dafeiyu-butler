import AppKit
import Darwin

// 主窗口收起一分钟后界面会拆掉（AppModel.scheduleContentTeardown）。界面没了，只有界面用得上的东西也不必留着：
// 空间分析的目录树、缩略图和图标的缓存。再打开窗口时它们按需重新取。
// 放掉之后还要催一下内存分配器——释放的内存默认留在进程名下备用，“活动监视器”里看还是那么多。

extension AppModel {
    func releaseMemoryAfterTeardown() {
        // 目录树：正在扫描或删除时不放（见 SpaceLensViewModel.releaseForTeardown）
        spaceLens.releaseForTeardown()
        Task { await ThumbnailCache.shared.purge() }
        WallpaperModel.purgeThumbnails()
        // 启动器也用图标缓存：它正开着就先不动
        if !launcher.isVisible { IconCache.shared.purge() }
        // 等上面这些、还有刚拆掉的界面都释放完，再让分配器把空出来的页还给系统。在后台线程做：要把各个分配区过一遍
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 4) {
            malloc_zone_pressure_relief(nil, 0)
        }
    }
}
