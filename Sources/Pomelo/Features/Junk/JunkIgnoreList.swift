import Foundation
import PomeloCore

/// 动手清理之前，按“现在”的忽略列表把扫描结果再筛一遍。
///
/// 忽略列表只在扫描开始时读一次，结果之后一直留在内存里。扫描完再去设置里加的位置，结果里还在，
/// 照着清就把说好“永远不会被扫描或删除”的位置删了。所以智能清理和定时自动清理在真正删之前
/// 都用当时的忽略列表再过一遍，规则和扫描时一样（JunkScanner.resolveClaims）：
/// - 目标就是忽略的位置、或者在它里面：这个目标不清
/// - 目标里面有忽略的位置：加进这个目标的排除列表，删的时候跳过
/// - 目标全都落在忽略的位置里的条目：整条不清（它带的命令也不跑）
enum JunkIgnoreList {
    /// 忽略列表里的一个位置
    struct Rule: Hashable {
        /// 比较用的路径分量（NFC、小写）
        let key: [String]
        /// 原样的路径分量（往排除列表里加的时候用：删除时是按磁盘上的写法逐字比较的）
        let parts: [String]
    }

    /// 目标和一个忽略位置的关系
    enum Relation: Equatable {
        case unrelated
        /// 目标就是忽略的位置，或者在它里面
        case inside
        /// 忽略的位置在目标里面；remainder 是它相对目标多出来的那几级
        case contains(remainder: [String])
    }

    /// 比较用的路径分量：不管多余的斜杠，统一成 NFC、小写。
    /// 系统卷默认不分大小写；在分大小写的卷上最多是多跳过一个只差大小写的位置，不会多删
    static func key(_ path: String) -> [String] {
        parts(path).map { $0.precomposedStringWithCanonicalMapping.lowercased() }
    }

    static func parts(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    static func relation(ofTarget target: [String], to rule: Rule) -> Relation {
        if rule.key.count <= target.count {
            return target.starts(with: rule.key) ? .inside : .unrelated
        }
        return rule.key.starts(with: target) ? .contains(remainder: Array(rule.parts[target.count...])) : .unrelated
    }

    /// 把忽略列表整理成规则。每个位置两种写法都算：展开 ~ 之后原样的，和解析符号链接后的真实路径
    /// （/var 和 /private/var 这类差别；真实路径同时也是磁盘上实际的大小写）
    static func rules(_ ignored: [String], realpath: (String) -> String? = Paths.realpath) -> [Rule] {
        var out: [Rule] = []
        var seen = Set<Rule>()
        for raw in ignored {
            let expanded = Paths.expand(raw)
            // 空的记录不算（和扫描时一样，它什么都不挡）；“/” 挡住所有位置
            guard expanded.hasPrefix("/") else { continue }
            for form in [realpath(expanded), expanded].compactMap({ $0 }) {
                let rule = Rule(key: key(form), parts: parts(form))
                if seen.insert(rule).inserted { out.append(rule) }
            }
        }
        return out
    }

    static func apply(_ ignored: [String], to items: [JunkItem]) -> [JunkItem] {
        apply(rules: rules(ignored), to: items)
    }

    static func apply(rules: [Rule], to items: [JunkItem]) -> [JunkItem] {
        guard !rules.isEmpty else { return items }
        var out: [JunkItem] = []
        out.reserveCapacity(items.count)
        for var item in items {
            var kept: [JunkTarget] = []
            var changed = false
            for var jt in item.targets {
                let target = key(jt.target.path)
                var ignoredWhole = false
                var inner = Set<String>()
                for rule in rules {
                    switch relation(ofTarget: target, to: rule) {
                    case .unrelated: continue
                    case .inside: ignoredWhole = true
                    case .contains(let remainder):
                        // 和删除时一层层往下拼的写法保持一致：目标路径原样，后面接磁盘上的名字
                        inner.insert(remainder.reduce(jt.target.path) { Paths.join($0, $1) })
                    }
                    if ignoredWhole { break }
                }
                if ignoredWhole {
                    changed = true
                    continue
                }
                if !inner.isSubset(of: jt.target.excluded) {
                    jt.target.excluded = Array(inner.union(jt.target.excluded)).sorted()
                    changed = true
                }
                kept.append(jt)
            }
            if changed {
                // 目标全在忽略的位置里：整条不清
                if kept.isEmpty { continue }
                item.targets = kept
                item.size = kept.reduce(0) { $0 + $1.size } + item.commandSizeEstimate
                item.fileCount = kept.reduce(0) { $0 + $1.files }
            }
            out.append(item)
        }
        return out
    }
}
