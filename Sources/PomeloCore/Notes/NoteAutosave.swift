import Foundation

/// 切页时先把正文放回内存库。正在写盘和还没写的页面都要挡住目录重读，直到对应版本确实存好。
@MainActor
package final class NoteAutosave {
    /// true 表示也要更新修改时间。发出一批后再改同一页面，新的改动留给下一批。
    private var dirty: [String: Bool] = [:]
    private var writing: Batch?
    package var isWriting: Bool { writing != nil }
    package var pending: Set<String> { Set(dirty.keys).union(writing?.ids ?? []) }

    package init() {}

    package func mark(_ id: String, touch: Bool = true) {
        dirty[id] = touch || dirty[id] == true
    }

    /// false 表示上一批还没结束，调用方在它结束时再发一批。示例数据只更新内存。
    @discardableResult
    package func begin(editing: NotePage?, library: inout NoteLibrary, mtimes: [String: Date],
                       store: NoteStore?, completed: @escaping @MainActor () -> Void) -> Bool {
        if let editing, dirty[editing.id] != nil { library.upsert(editing) }
        // 上一批可能还会失败。即使此时没有新输入，也要保留用户点的“重试”。
        guard writing == nil else { return false }
        guard !dirty.isEmpty else { return true }
        guard let store else { dirty.removeAll(); return true }
        let batch = Batch(changes: dirty, library: library, mtimes: mtimes, store: store)
        writing = batch
        dirty.removeAll()
        batch.queue.async { [weak self] in
            DispatchQueue.main.async {
                // 退出或删除前可能已经同步取走了这一批，不能误收下一批。
                if self?.writing === batch { completed() }
            }
        }
        return true
    }

    /// 正常由后台写完后的回调调用。退出、删除等必须按顺序执行的操作也可以主动等它写完。
    package func finish(library: inout NoteLibrary, editing: inout NotePage?, mtimes: inout [String: Date]) -> Error? {
        guard let batch = writing else { return nil }
        var failure: Error?
        for (id, result) in batch.results() {
            switch result {
            case .success(let saved):
                mtimes[id] = saved.modified
                // 永远不把旧批次的正文覆盖到新草稿上。
                if var page = library[id] {
                    page.meta.updated = saved.updated
                    library.upsert(page)
                }
                if editing?.id == id { editing?.meta.updated = saved.updated }
            case .failure(let error):
                mark(id, touch: batch.changes[id] == true)
                failure = failure ?? error
            }
        }
        writing = nil
        return failure
    }

    /// 重读时保留本地草稿和它上次读盘时的时间。这样下一次加锁保存时能发现外部改写。
    package func merge(changed: [NotePage], times: [String: Date], full: Bool,
                       library: inout NoteLibrary, mtimes: inout [String: Date]) {
        let held = pending
        var next = full ? NoteLibrary(pages: held.compactMap { library[$0] }) : library
        for id in next.pages.keys where times[id] == nil && !held.contains(id) { next.remove(id) }
        for page in changed where !held.contains(page.id) { next.upsert(page) }
        var stamps = times
        for id in held { stamps[id] = mtimes[id] }
        library = next
        mtimes = stamps
    }

    /// 输出只在串行队列上读写，后台不等主线程，退出时才能安全地等后台。
    private final class Batch: @unchecked Sendable {
        typealias Saved = (updated: Date, modified: Date?)
        let queue = DispatchQueue(label: "app.dafeiyu.notes.save", qos: .userInitiated)
        let changes: [String: Bool]
        var ids: Set<String> { Set(changes.keys) }
        private var output: [String: Result<Saved, Error>] = [:]

        init(changes: [String: Bool], library: NoteLibrary, mtimes: [String: Date], store: NoteStore) {
            self.changes = changes
            queue.async { [self] in
                for (id, touch) in changes {
                    output[id] = Result {
                        guard var page = library[id] else { throw NoteError.notFound(id) }
                        if page.blocks.count == 1, page.blocks[0].kind == .paragraph, page.blocks[0].text.isEmpty {
                            page.blocks = []
                        }
                        return try store.withLock {
                            let path = store.path(for: id)
                            if let known = mtimes[id], let now = NoteStore.modificationDate(path), now != known {
                                guard let theirs = store.load(id) else { throw CocoaError(.fileReadUnknown) }
                                if !theirs.sameContent(as: page) { try store.writeHistory(theirs) }
                            }
                            let saved = try store.writeHoldingLock(page, touch: touch, titles: library.title)
                            return (saved.meta.updated, NoteStore.modificationDate(path))
                        }
                    }
                }
            }
        }

        func results() -> [String: Result<Saved, Error>] { queue.sync { output } }
    }
}
