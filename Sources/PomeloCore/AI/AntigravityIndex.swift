import Foundation
import SQLite3

/// Antigravity CLI 的会话索引（~/.gemini/antigravity-cli/conversation_summaries.db）。
///
/// token 账本只从里面查一样东西：每个会话的工作目录（workspace_uris），好把用量归到项目上——
/// 它的会话记录里没有工作目录。标题、摘要这些列一概不读。
/// 只读打开，另外再设 query_only；Antigravity 正在写的时候最多等 50 毫秒，等不到就当这次读不了。
enum AntigravityIndex {
    /// 会话 id → 工作目录（有好几个时取第一个）。数据库不存在、打不开或者表不是预期的样子时返回 nil
    static func workspaces(database path: String) -> [String: String]? {
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 50)
        sqlite3_exec(db, "PRAGMA query_only = 1", nil, nil, nil)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT conversation_id, workspace_uris FROM conversation_summaries", -1, &statement, nil) == SQLITE_OK,
              let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        var out: [String: String] = [:]
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { return nil }   // 被占用、读到一半出错：不要半张表
            guard let id = sqlite3_column_text(statement, 0), let uris = sqlite3_column_text(statement, 1) else { continue }
            if let dir = directory(fromURIs: String(cString: uris)) { out[String(cString: id)] = dir }
        }
        return out
    }

    /// `["file:///Users/x/proj","file:///Users/x/other"]` → `/Users/x/proj`。只认本机的 file:// 地址
    static func directory(fromURIs text: String) -> String? {
        guard let data = text.data(using: .utf8), let list = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return nil }
        for case let item as String in list {
            guard let url = URL(string: item), url.isFileURL else { continue }
            var path = url.path
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            if !path.isEmpty { return path }
        }
        return nil
    }
}
