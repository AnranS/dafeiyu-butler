import Foundation

/// 版本号比较：“2.10.0” 比 “2.9.1” 新；前缀 v 和后缀（-beta 等）忽略，缺的段按 0
public enum VersionCompare {
    public static func isNewer(_ a: String, than b: String) -> Bool {
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    static func parts(_ s: String) -> [Int] {
        let core = s.trimmingCharacters(in: .whitespaces).drop { $0 == "v" || $0 == "V" }
        return core.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
    }
}
