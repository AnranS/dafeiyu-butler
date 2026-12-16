import AppKit
import QuartzCore

// 深海背景的几层“质感”：焦散光纹、颗粒。纹理都是能无缝拼接的小图，只生成一次；
// 铺满和漂移都交给 Core Animation（CAReplicatorLayer 复制、图层动画在系统的渲染进程里跑），本进程不逐帧画。
//
// 为什么不用 Metal 着色器：试过一版全屏片元着色器（流动的光、光束、焦散、胶片颗粒一次画完），样子最好，
// 但本进程第一次往 GPU 提交渲染，系统就给这个进程记上两百多 MB 的显存（M4 Max 上实测：64×64 的空着色器也是 235 MB），
// 窗口开着时内存从一百多 MB 涨到三四百 MB。Core Animation 的图层在 WindowServer 里合成，不记在本进程头上。

/// 把一张能无缝拼接的小图铺满一块区域：两层 CAReplicatorLayer（一行 × 若干行）复制同一个图层。
/// 四周各多铺一格，整体漂移正好一格再从头来，看不出接缝、也看不出循环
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

    /// 匀速漂移：每 duration 秒走一格（dx、dy 取 -1、0、1，整格才首尾相接）
    func drift(dx: CGFloat, dy: CGFloat, duration: Double) {
        guard side > 0 else { return }
        let start = CGPoint(x: -side, y: -side)
        let a = CABasicAnimation(keyPath: "position")
        a.fromValue = NSValue(point: start)
        a.toValue = NSValue(point: CGPoint(x: start.x + dx * side, y: start.y + dy * side))
        a.duration = duration
        a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .linear)
        grid.add(slowAnimation(a), forKey: "drift")
    }

    func stop() { grid.removeAllAnimations() }
}

/// 深海背景用的纹理（按颜色缓存；在后台线程生成，生成好之前那一层先空着）
enum SeaTextures {
    /// 焦散光纹：环面上的 Voronoi 图取“离最近两个点的距离差”，差很小的地方（格子的边）就是亮的光纹；
    /// 坐标先按周期函数扭一扭，光纹是弯的；光纹用高斯衰减、沿着光纹忽明忽暗，再糊一遍，是柔的光而不是一张网。
    /// 所有扭曲和距离都按一格回绕，所以左右、上下能无缝拼接
    static func caustic(pixels px: Int, seed: UInt64, rgb: (CGFloat, CGFloat, CGFloat)) -> CGImage? {
        var rng = SplitMix(seed)
        let points = (0..<26).map { _ in (rng.unit(), rng.unit()) }
        let tau = Double.pi * 2
        let inv = 1 / Double(px)
        var value = [Double](repeating: 0, count: px * px)
        for y in 0..<px {
            let v = Double(y) * inv
            for x in 0..<px {
                let u = Double(x) * inv
                let wu = u + 0.035 * sin(tau * (v * 2 + 0.3)) + 0.02 * sin(tau * (u * 3 + v))
                let wv = v + 0.035 * sin(tau * (u * 2 + 0.7)) + 0.02 * cos(tau * (v * 3 - u))
                var f1 = 9.0, f2 = 9.0
                for p in points {
                    var dx = abs(wu - p.0).truncatingRemainder(dividingBy: 1)
                    var dy = abs(wv - p.1).truncatingRemainder(dividingBy: 1)
                    dx = min(dx, 1 - dx)
                    dy = min(dy, 1 - dy)
                    let d = dx * dx + dy * dy
                    if d < f1 { f2 = f1; f1 = d } else if d < f2 { f2 = d }
                }
                let edge = f2.squareRoot() - f1.squareRoot()
                let ridge = exp(-(edge * edge) / (0.022 * 0.022))
                let vary = 0.45 + 0.55 * (0.5 + 0.5 * sin(tau * (u * 2 + v)) * cos(tau * (v * 3 - u)))
                value[y * px + x] = ridge * vary
            }
        }
        // 糊两遍（按一格回绕的 3×3 平均），边缘更柔，不像一张网
        var out = value
        for _ in 0..<2 {
            for y in 0..<px {
                for x in 0..<px {
                    var sum = 0.0
                    for oy in -1...1 {
                        let yy = (y + oy + px) % px
                        for ox in -1...1 { sum += value[yy * px + (x + ox + px) % px] }
                    }
                    out[y * px + x] = sum / 9
                }
            }
            value = out
        }
        var data = [UInt8](repeating: 0, count: px * px * 4)
        for (k, a) in out.enumerated() {
            let alpha = min(1, a) * 255
            let i = k * 4
            data[i] = UInt8(Double(rgb.0) * alpha)
            data[i + 1] = UInt8(Double(rgb.1) * alpha)
            data[i + 2] = UInt8(Double(rgb.2) * alpha)
            data[i + 3] = UInt8(alpha)
        }
        return image(data, px)
    }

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

/// 固定种子的随机数（纹理、海雪的位置每次打开都一样）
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
