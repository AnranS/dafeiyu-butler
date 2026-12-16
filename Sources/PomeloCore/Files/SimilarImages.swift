import Accelerate
import Foundation
import ImageIO
import Vision

public struct SimilarImage: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let fileSize: Int64
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let date: Date
    /// 分析这张图片那一刻的指纹：删除前拿它核对文件有没有再变过（见 StaleCheck）
    public let stamp: FileStamp
    public var pixels: Int { pixelWidth * pixelHeight }
}

public struct SimilarImageGroup: Identifiable, Hashable, Sendable {
    public var id: String { images.first?.path ?? UUID().uuidString }
    public var images: [SimilarImage]
    /// 建议保留：分辨率最高、其次文件最大、其次最新
    public var best: SimilarImage? {
        images.max { ($0.pixels, $0.fileSize, $0.date) < ($1.pixels, $1.fileSize, $1.date) }
    }
    public var reclaimable: Int64 {
        guard let b = best else { return 0 }
        return images.filter { $0.path != b.path }.reduce(0) { $0 + $1.fileSize }
    }

    /// 相机照片：才会被自动勾选。PNG / WebP / 截图多半是设计稿、素材或内容不同但外观相近的界面截图，只列出不自动勾选
    public var isPhotoGroup: Bool {
        images.allSatisfy { SimilarImageGroup.photoExtensions.contains(($0.name as NSString).pathExtension.lowercased()) }
    }

    static let photoExtensions: Set<String> = ["jpg", "jpeg", "heic", "heif", "dng", "cr2", "cr3", "nef", "arw", "raf"]
}

public enum SimilarImageFinder {
    public enum Sensitivity: String, CaseIterable, Identifiable, Sendable {
        case strict, normal, loose
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .strict: return L("几乎相同")
            case .normal: return L("相似")
            case .loose: return L("宽松")
            }
        }
        /// Vision 特征向量欧氏距离阈值（经实测标定）
        public var threshold: Float {
            switch self {
            case .strict: return 0.25
            case .normal: return 0.42
            case .loose: return 0.55
            }
        }
    }

    public struct Progress: Sendable {
        public var phase: String
        public var fraction: Double
    }

    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "bmp", "gif", "webp", "dng", "cr2", "cr3", "nef", "arw", "raf"]
    /// 相机的 RAW 格式：文件里带着相机生成好的预览图
    static let rawExtensions: Set<String> = ["dng", "cr2", "cr3", "nef", "arw", "raf"]

    /// 同时分析几张图。读图、缩小是 CPU 上的活，核心多就多开几个；Vision 那一步自己会排队，再多也不会更快
    static var analysisWorkers: Int { min(8, max(4, ProcessInfo.processInfo.activeProcessorCount - 2)) }

    struct Entry {
        let image: SimilarImage
        let vector: [Float]
    }

    public static func find(roots: [String], sensitivity: Sensitivity, cancel: CancelToken,
                            progress: @escaping @Sendable (Progress) -> Void) -> [SimilarImageGroup] {
        // 1. 收集图片
        let collected = Locked([(String, BulkEntry)]())
        var options = WalkOptions.userFiles(includeLibrary: false)
        options.skipHidden = true
        options.skipGitRepositories = true
        options.excludedNames.formUnion(DuplicateFinder.devDirectoryNames)
        FileWalker.walk(roots: roots, options: options, cancel: cancel,
                        progress: { _, _, path in progress(Progress(phase: L("正在查找图片：\(Paths.display(path))"), fraction: 0.02)) },
                        onFiles: { dir, files in
                            var local: [(String, BulkEntry)] = []
                            for e in files where e.logicalSize >= 20_000 && !e.isDataless {
                                let ext = (e.name as NSString).pathExtension.lowercased()
                                if imageExtensions.contains(ext) { local.append((Paths.join(dir, e.name), e)) }
                            }
                            if !local.isEmpty { collected.withLock { $0.append(contentsOf: local) } }
                        })
        // 硬链接 / 同一文件的多个路径只算一次
        var seenIDs = Set<UInt64>()
        let files = collected.withLock { $0 }.filter { seenIDs.insert($0.1.fileID).inserted }
        if cancel.isCancelled || files.count < 2 { return [] }

        // 2. 计算特征向量（Vision，ANE / GPU 加速）
        let entries = Locked([Entry?](repeating: nil, count: files.count))
        let done = Counter()
        let throttle = Throttle(interval: 0.15)
        // 各个线程从同一个计数器领下一张：图片大小差很多（RAW 几十 MB、截图几百 KB），按固定间隔分的话会有线程早早闲下来
        let next = Locked(0)
        DispatchQueue.concurrentPerform(iterations: min(analysisWorkers, files.count)) { _ in
            while !cancel.isCancelled {
                let i = next.withLock { n -> Int in
                    defer { n += 1 }
                    return n
                }
                if i >= files.count { break }
                autoreleasepool {
                    let (path, e) = files[i]
                    // 读图前后各取一次指纹：对不上说明分析的过程中文件被改了，这张不算
                    if let before = FileStamp.current(path), !before.isDirectory,
                       let (vec, wpx, hpx) = featurePrint(path: path), FileStamp.current(path) == before {
                        let img = SimilarImage(path: path, name: e.name, fileSize: e.allocatedSize, pixelWidth: wpx,
                                               pixelHeight: hpx, date: Date(timeIntervalSince1970: max(e.creationTime, 0)),
                                               stamp: before)
                        entries.withLock { $0[i] = Entry(image: img, vector: vec) }
                    }
                }
                done.add(1)
                if throttle.shouldFire() {
                    progress(Progress(phase: L("正在分析图片（\(done.value)/\(files.count)）"),
                                      fraction: 0.05 + 0.85 * Double(done.value) / Double(files.count)))
                }
            }
        }
        if cancel.isCancelled { return [] }
        let list = entries.withLock { $0 }.compactMap { $0 }.sorted { $0.image.date < $1.image.date }
        progress(Progress(phase: L("正在比较相似度"), fraction: 0.92))

        // 3. 比较：数量不多时两两比较；很多时只比较拍摄时间相邻的图片
        let n = list.count
        let window = n <= 4000 ? n : 400
        let threshold2 = sensitivity.threshold * sensitivity.threshold
        var parent = Array(0..<n)
        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
            return x
        }
        for i in 0..<n {
            if cancel.isCancelled { return [] }
            let a = list[i].vector
            let upper = min(n, i + 1 + window)
            if i + 1 >= upper { continue }
            for j in (i + 1)..<upper {
                let b = list[j].vector
                guard a.count == b.count else { continue }
                var d2: Float = 0
                vDSP_distancesq(a, 1, b, 1, &d2, vDSP_Length(a.count))
                if d2 < threshold2 {
                    let ra = find(i), rb = find(j)
                    if ra != rb { parent[rb] = ra }
                }
            }
        }
        var buckets: [Int: [Int]] = [:]
        for i in 0..<n { buckets[find(i), default: []].append(i) }
        // 并查集会把 A~B、B~C 串成一组（A 与 C 可能并不像）。最终每组只保留与“建议保留的那张”直接相似的图片
        var groups: [SimilarImageGroup] = []
        for (_, members) in buckets where members.count > 1 {
            guard let best = members.max(by: { a, b in
                let x = list[a].image, y = list[b].image
                return (x.pixels, x.fileSize, x.date) < (y.pixels, y.fileSize, y.date)
            }) else { continue }
            let bv = list[best].vector
            let close = members.filter { i in
                if i == best { return true }
                let v = list[i].vector
                guard v.count == bv.count else { return false }
                var d2: Float = 0
                vDSP_distancesq(bv, 1, v, 1, &d2, vDSP_Length(v.count))
                return d2 < threshold2
            }
            if close.count > 1 {
                groups.append(SimilarImageGroup(images: close.map { list[$0].image }.sorted { $0.date < $1.date }))
            }
        }
        groups.sort { $0.reclaimable > $1.reclaimable }
        progress(Progress(phase: L("完成"), fraction: 1))
        return groups
    }

    /// 返回特征向量与原图像素尺寸。
    public static func featurePrint(path: String) -> ([Float], Int, Int)? {
        let url = URL(fileURLWithPath: path) as CFURL
        guard let src = CGImageSourceCreateWithURL(url, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let w = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let h = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let isRaw = rawExtensions.contains((path as NSString).pathExtension.lowercased())
        guard let cg = analysisImage(src, preferEmbeddedPreview: isRaw) else { return nil }
        let request = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do { try handler.perform([request]) } catch { return nil }
        guard let obs = request.results?.first else { return nil }
        return (vector(of: obs), w, h)
    }

    /// 给 Vision 看的小图（最长边 384 像素，已按拍摄方向转正）。
    /// - Parameter preferEmbeddedPreview: 先试文件里自带的预览图。RAW 一张几十 MB，整张解出来再缩小要零点几秒，
    ///   而相机写进去的预览图直接就能用；预览图太小（不到 256 像素）或者没有时，照旧解整张
    static func analysisImage(_ src: CGImageSource, preferEmbeddedPreview: Bool) -> CGImage? {
        var opts: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: 384,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if preferEmbeddedPreview {
            opts[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary), max(cg.width, cg.height) >= 256 {
                return cg
            }
            opts[kCGImageSourceCreateThumbnailFromImageIfAbsent] = nil
        }
        opts[kCGImageSourceCreateThumbnailFromImageAlways] = true
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    static func vector(of obs: VNFeaturePrintObservation) -> [Float] {
        let data = obs.data
        switch obs.elementType {
        case .float:
            return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self).prefix(obs.elementCount)) }
        case .double:
            return data.withUnsafeBytes { Array($0.bindMemory(to: Double.self).prefix(obs.elementCount)).map { Float($0) } }
        default:
            return []
        }
    }
}
