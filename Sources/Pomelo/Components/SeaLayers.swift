import AppKit
import QuartzCore

// 深海背景最上面那层很淡的颗粒：一张能无缝拼接的小图，只生成一次，
// 用 CAReplicatorLayer 铺满（复制交给 Core Animation，本进程不逐帧画）。
//
// 为什么不用 Metal 着色器：试过一版全屏片元着色器（流动的光、光束、焦散、胶片颗粒一次画完），样子最好，
// 但本进程第一次往 GPU 提交渲染，系统就给这个进程记上两百多 MB 的显存（M4 Max 上实测：64×64 的空着色器也是 235 MB），
// 窗口开着时内存从一百多 MB 涨到三四百 MB。Core Animation 的图层在 WindowServer 里合成，不记在本进程头上。

/// 把一张能无缝拼接的小图铺满一块区域：两层 CAReplicatorLayer（一行 × 若干行）复制同一个图层
final class TiledLayer: CALayer {
    private let tile = CALayer()
    private let row = CAReplicatorLayer()
    private let grid = CAReplicatorLayer()
    private var side: CGFloat = 0

    override init() {
        super.init()
        masksToBounds = true
        row.addSublayer(tile)
        grid.addSublayer(row)
        addSublayer(grid)
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 铺满 bounds；side 是一格的边长（点），图片缩放到这一格
    func layout(side: CGFloat, image: CGImage?) {
        self.side = side
        tile.contents = image
        tile.contentsGravity = .resize
        tile.frame = CGRect(x: 0, y: 0, width: side, height: side)
        let cols = Int((bounds.width / side).rounded(.up)) + 2
        let rows = Int((bounds.height / side).rounded(.up)) + 2
        row.instanceCount = cols
        row.instanceTransform = CATransform3DMakeTranslation(side, 0, 0)
        row.frame = CGRect(x: 0, y: 0, width: CGFloat(cols) * side, height: side)
        grid.instanceCount = rows
        grid.instanceTransform = CATransform3DMakeTranslation(0, side, 0)
        // 从左下角外面一格开始铺，往哪个方向漂都有富余
        grid.anchorPoint = .zero
        grid.bounds = CGRect(x: 0, y: 0, width: CGFloat(cols) * side, height: CGFloat(rows) * side)
        grid.position = CGPoint(x: -side, y: -side)
        grid.removeAllAnimations()
    }

}

/// 深海背景用的纹理（在后台线程生成一次，缓存起来；生成好之前那一层先空着）
enum SeaTextures {
    /// 细颗粒：黑白随机点，透明度也随机。叠在最上面一层，压住渐变的色带
    static func grain(pixels px: Int, seed: UInt64) -> CGImage? {
        var rng = SplitMix(seed)
        var data = [UInt8](repeating: 0, count: px * px * 4)
        for i in stride(from: 0, to: data.count, by: 4) {
            let a = rng.unit() * 0.55
            let white = rng.unit() > 0.5
            let c = UInt8(white ? a * 255 : 0)
            data[i] = c
            data[i + 1] = c
            data[i + 2] = c
            data[i + 3] = UInt8(a * 255)
        }
        return image(data, px)
    }

    private static func image(_ data: [UInt8], _ px: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(data) as CFData),
              let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: px, height: px, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: px * 4, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // 生成过的留着（窗口重新打开、换深浅色时不用再算）。只在主线程读写
    @MainActor private static var cache: [String: CGImage] = [:]
    @MainActor private static var pending: [String: [(CGImage?) -> Void]] = [:]

    /// 拿一张纹理：有现成的直接给；没有就在后台生成，好了在主线程回调
    @MainActor static func load(_ key: String, make: @escaping @Sendable () -> CGImage?, done: @escaping (CGImage?) -> Void) {
        if let hit = cache[key] { return done(hit) }
        if pending[key] != nil { pending[key]?.append(done); return }
        pending[key] = [done]
        DispatchQueue.global(qos: .utility).async {
            let img = make()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let img { cache[key] = img }
                    let waiting = pending.removeValue(forKey: key) ?? []
                    waiting.forEach { $0(img) }
                }
            }
        }
    }
}

/// 固定种子的随机数（颗粒、海雪的位置每次打开都一样）
struct SplitMix {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// 0..<1
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}
