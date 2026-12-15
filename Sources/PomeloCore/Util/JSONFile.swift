import Foundation

/// 读 App 自己存的 JSON 文件（壁纸收藏、清理记录、启动器的使用记忆……）。
///
/// 文件在、但解不开（写到一半断电、被别的版本写成了不认识的格式）时，以前的做法是当成空的继续用，
/// 下一次保存就把原来的内容盖掉了，收藏和记录就这么没了。
/// 这里在返回 nil 之前先把原文件改名留一份（`文件名.corrupt-时间戳`），之后还能手动找回来
public enum JSONFile {
    /// 每个文件最多留几份解不开的旧文件
    static let keptCopies = 3

    public static func load<T: Decodable>(_ type: T.Type = T.self, from path: String,
                                          decoder: JSONDecoder = JSONDecoder()) -> T? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        if let value = try? decoder.decode(type, from: data) { return value }
        if !data.isEmpty { quarantine(path) }
        return nil
    }

    /// 把解不开的文件改名留底，返回新路径
    @discardableResult
    public static func quarantine(_ path: String, now: Date = Date()) -> String? {
        let fm = FileManager.default
        let stamp = Int(now.timeIntervalSince1970)
        var dest = "\(path).corrupt-\(stamp)"
        var n = 1
        while fm.fileExists(atPath: dest) {
            n += 1
            dest = "\(path).corrupt-\(stamp)-\(n)"
        }
        do { try fm.moveItem(atPath: path, toPath: dest) } catch { return nil }
        // 只留最近几份，别越攒越多
        let dir = (path as NSString).deletingLastPathComponent
        let prefix = (path as NSString).lastPathComponent + ".corrupt-"
        let copies = ((try? fm.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { $0.hasPrefix(prefix) }
            .map { name -> (name: String, date: Date) in
                let full = (dir as NSString).appendingPathComponent(name)
                let date = (try? fm.attributesOfItem(atPath: full)[.modificationDate] as? Date) ?? .distantPast
                return (name, date)
            }
            .sorted { ($0.date, $0.name) > ($1.date, $1.name) }
        // 刚改名的这一份一定留着
        let current = (dest as NSString).lastPathComponent
        var kept = 1
        for copy in copies where copy.name != current {
            if kept < keptCopies { kept += 1; continue }
            try? fm.removeItem(atPath: (dir as NSString).appendingPathComponent(copy.name))
        }
        return dest
    }
}
