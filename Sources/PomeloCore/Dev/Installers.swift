import CryptoKit
import Foundation

// 安装 / 卸载 / 切换各语言的版本：
// - Node.js、Go：下载官方发行包，校验 SHA-256，解压到开发环境目录（node/v24.11.1、go/1.27.3），不需要管理员权限
// - Python：uv（uv python install / uninstall）
// - Rust：rustup（toolchain install / uninstall / default）
// 下载源可以选官方或国内镜像。

public enum DevMirror: String, Codable, CaseIterable, Sendable, Identifiable {
    case official, china
    public var id: String { rawValue }
    public var title: String { self == .official ? L("官方") : L("国内镜像") }

    /// 系统地区是中国大陆时默认用国内镜像
    public static var suggested: DevMirror { Locale.current.region?.identifier == "CN" ? .china : .official }

    var nodeBase: String { self == .official ? "https://nodejs.org/dist" : "https://npmmirror.com/mirrors/node" }
    var goIndex: String { self == .official ? "https://go.dev/dl/?mode=json&include=all" : "https://golang.google.cn/dl/?mode=json&include=all" }
    var goDownload: String { self == .official ? "https://go.dev/dl" : "https://golang.google.cn/dl" }

    /// uv / rustup 用的环境变量
    public var toolEnvironment: [String: String] {
        guard self == .china else { return [:] }
        return [
            "UV_PYTHON_INSTALL_MIRROR": "https://registry.npmmirror.com/-/binary/python-build-standalone",
            "RUSTUP_DIST_SERVER": "https://rsproxy.cn",
            "RUSTUP_UPDATE_ROOT": "https://rsproxy.cn/rustup",
        ]
    }
}

public enum InstallError: Error, LocalizedError {
    case http(Int, String)
    case checksum(String)
    case notFound(String)
    case exists(String)
    case extract(String)
    /// 服务器给的版本号 / 文件名不是普通的名字（带斜杠、.. 之类）
    case invalidName(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .http(let code, let url): return L("下载失败（HTTP \(code)）：\(url)")
        case .checksum(let file): return L("\(file) 的 SHA-256 校验不一致，已放弃安装")
        case .notFound(let what): return L("找不到 \(what)")
        case .exists(let path): return L("已经安装过了：\(Paths.display(path))")
        case .extract(let msg): return L("解压失败：\(msg)")
        case .invalidName(let name): return L("服务器返回的名字不合规，已放弃安装：\(name)")
        case .cancelled: return L("已取消")
        }
    }
}

// MARK: - 下载

/// 带进度的下载（每 0.5 秒回调一次），可以取消
final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<URL, Error>?
    private let log: @Sendable (String) -> Void
    private var lastReport = Date.distantPast
    private let destination: URL

    private init(destination: URL, log: @escaping @Sendable (String) -> Void) {
        self.destination = destination
        self.log = log
    }

    static func download(_ url: URL, to destination: URL, cancel: CancelToken, log: @escaping @Sendable (String) -> Void) async throws -> URL {
        let d = Downloader(destination: destination, log: log)
        let session = URLSession(configuration: .default, delegate: d, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        log(L("下载 \(url.absoluteString)"))
        let task = session.downloadTask(with: url)
        let watcher = Task.detached {
            while !Task.isCancelled {
                if cancel.isCancelled { task.cancel(); return }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        defer { watcher.cancel() }
        return try await withCheckedThrowingContinuation { c in
            d.continuation = c
            task.resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard Date().timeIntervalSince(lastReport) > 0.5 else { return }
        lastReport = Date()
        if totalBytesExpectedToWrite > 0 {
            let pct = Int(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) * 100)
            log(L("已下载 \(ByteFormat.string(totalBytesWritten)) / \(ByteFormat.string(totalBytesExpectedToWrite))（\(pct)%）"))
        } else {
            log(L("已下载 \(ByteFormat.string(totalBytesWritten))"))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            continuation?.resume(throwing: InstallError.http(code, downloadTask.originalRequest?.url?.absoluteString ?? ""))
            continuation = nil
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            continuation?.resume(returning: destination)
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let cancelled = (error as NSError).code == NSURLErrorCancelled
        continuation?.resume(throwing: cancelled ? InstallError.cancelled : error)
        continuation = nil
    }
}

enum Archive {
    static func sha256(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 解压到一个临时目录里，返回解出来的唯一一个顶层目录
    static func extract(_ file: URL, in parent: String) throws -> String {
        let tmp = Paths.join(parent, ".dafeiyu-extract-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        let r = Shell.run("/usr/bin/tar", ["-xf", file.path, "-C", tmp], timeout: 600)
        guard r.ok else {
            try? FileManager.default.removeItem(atPath: tmp)
            throw InstallError.extract(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let top = Paths.children(tmp)
        guard top.count == 1 else {
            try? FileManager.default.removeItem(atPath: tmp)
            throw InstallError.extract(L("压缩包结构不对"))
        }
        return Paths.join(tmp, top[0])
    }

    /// 服务器给的版本号、文件名要拼进本地路径和下载地址，只认普通的名字：字母或数字开头，后面只有字母、数字和 . _ + -，
    /// 不能有连着的两个点。斜杠、开头的点、.. 一律不要——不然镜像站（或者被劫持的连接）返回一个 "../../x"，
    /// 东西就解压到开发环境目录外面去了。
    /// 这里特意不用正则：ICU 的 $ 在结尾的换行符前面也算匹配，"v1.2.3\n" 会被放进来
    static func isSafeName(_ s: String) -> Bool {
        let bytes = Array(s.utf8)
        guard let first = bytes.first, bytes.count <= 128 else { return false }
        func alphanumeric(_ b: UInt8) -> Bool { (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b) }
        guard alphanumeric(first) else { return false }
        var previous: UInt8 = 0
        for b in bytes {
            guard alphanumeric(b) || b == 46 || b == 95 || b == 43 || b == 45 else { return false }   // . _ + -
            if b == 46 && previous == 46 { return false }
            previous = b
        }
        return true
    }

    /// 把不合规的名字放进报错信息之前：截短，控制字符和非 ASCII 换成问号（它是别人给的，不能原样显示）
    static func printable(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.prefix(60).map { (32...126).contains($0.value) ? $0 : "?" }))
    }

    static var cacheDirectory: String {
        let dir = Brand.cache("Downloads")
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }
}

// MARK: - Node.js

public enum NodeDist {
    public struct Release: Decodable, Sendable, Identifiable, Hashable {
        public var version: String
        public var date: String
        /// LTS 代号（不是 LTS 时为 nil）
        public var lts: String?
        public var security: Bool
        public var id: String { version }
        public var major: Int { Int(version.dropFirst().split(separator: ".").first ?? "") ?? 0 }

        enum CodingKeys: String, CodingKey { case version, date, lts, security }

        public init(version: String, date: String, lts: String?, security: Bool = false) {
            self.version = version
            self.date = date
            self.lts = lts
            self.security = security
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decode(String.self, forKey: .version)
            date = (try? c.decode(String.self, forKey: .date)) ?? ""
            // lts 是 false 或代号字符串
            lts = try? c.decode(String.self, forKey: .lts)
            security = (try? c.decode(Bool.self, forKey: .security)) ?? false
        }
    }

    public static var platform: String {
        #if arch(arm64)
        return "darwin-arm64"
        #else
        return "darwin-x64"
        #endif
    }

    public static func releases(mirror: DevMirror) async throws -> [Release] {
        let url = URL(string: mirror.nodeBase + "/index.json")!
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw InstallError.http((response as? HTTPURLResponse)?.statusCode ?? 0, url.absoluteString) }
        return try JSONDecoder().decode([Release].self, from: data)
    }

    /// 推荐列表：每个大版本的最新一版，最近的 LTS 和当前版，最多 count 个
    public static func featured(_ all: [Release], count: Int = 8) -> [Release] {
        var latestPerMajor: [Int: Release] = [:]
        for r in all where latestPerMajor[r.major] == nil { latestPerMajor[r.major] = r }   // index.json 按新到旧排
        let majors = latestPerMajor.keys.sorted(by: >)
        guard let newest = majors.first else { return [] }
        // 当前版 + 所有还在维护的 LTS（偶数大版本，最近 3 个）
        let picks = majors.filter { $0 == newest || (latestPerMajor[$0]?.lts != nil && $0 >= newest - 6) }
        return Array(picks.prefix(count).compactMap { latestPerMajor[$0] })
    }

    /// 下载、校验、解压到 root/node/<版本>，返回安装目录
    public static func install(_ version: String, root: String, mirror: DevMirror, cancel: CancelToken,
                               log: @escaping @Sendable (String) -> Void) async throws -> String {
        // 版本号来自服务器的 index.json，下面要拼进安装目录和下载地址
        guard Archive.isSafeName(version) else { throw InstallError.invalidName(Archive.printable(version)) }
        let dest = Paths.join(root, "node", version)
        guard !Paths.exists(dest) else { throw InstallError.exists(dest) }
        let file = "node-\(version)-\(platform).tar.xz"
        let base = "\(mirror.nodeBase)/\(version)"
        guard let sumsURL = URL(string: "\(base)/SHASUMS256.txt"), let fileURL = URL(string: "\(base)/\(file)") else {
            throw InstallError.invalidName(Archive.printable(version))
        }
        log(L("读取校验值 SHASUMS256.txt"))
        let (sums, response) = try await URLSession.shared.data(from: sumsURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw InstallError.http((response as? HTTPURLResponse)?.statusCode ?? 0, "\(base)/SHASUMS256.txt") }
        guard let expected = String(decoding: sums, as: UTF8.self).split(separator: "\n")
            .first(where: { $0.hasSuffix("  " + file) })?.split(separator: " ").first.map(String.init) else {
            throw InstallError.notFound(L("\(file) 的校验值"))
        }
        let tmp = URL(fileURLWithPath: Paths.join(Archive.cacheDirectory, file))
        let downloaded = try await Downloader.download(fileURL, to: tmp, cancel: cancel, log: log)
        defer { try? FileManager.default.removeItem(at: downloaded) }
        log(L("校验 SHA-256"))
        guard try Archive.sha256(downloaded) == expected else { throw InstallError.checksum(file) }
        if cancel.isCancelled { throw InstallError.cancelled }
        log(L("解压到 \(Paths.display(dest))"))
        try FileManager.default.createDirectory(atPath: Paths.join(root, "node"), withIntermediateDirectories: true)
        let extracted = try Archive.extract(downloaded, in: Paths.join(root, "node"))
        defer { try? FileManager.default.removeItem(atPath: Paths.parent(extracted)) }
        try FileManager.default.moveItem(atPath: extracted, toPath: dest)
        log(L("完成：\(Paths.display(Paths.join(dest, "bin/node")))"))
        return dest
    }
}

// MARK: - Go

public enum GoDist {
    public struct File: Decodable, Sendable, Hashable {
        public var filename: String
        public var os: String
        public var arch: String
        public var sha256: String
        public var size: Int64
        public var kind: String
    }

    public struct Release: Decodable, Sendable, Identifiable, Hashable {
        public var version: String   // go1.27.3
        public var stable: Bool
        public var files: [File]
        public var id: String { version }
        public var number: String { version.hasPrefix("go") ? String(version.dropFirst(2)) : version }
        /// 1.27
        public var minor: String { number.split(separator: ".").prefix(2).joined(separator: ".") }
    }

    public static var arch: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "amd64"
        #endif
    }

    public static func releases(mirror: DevMirror) async throws -> [Release] {
        let url = URL(string: mirror.goIndex)!
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw InstallError.http((response as? HTTPURLResponse)?.statusCode ?? 0, url.absoluteString) }
        return try JSONDecoder().decode([Release].self, from: data)
    }

    /// 最近几个小版本各自最新的稳定版
    public static func featured(_ all: [Release], count: Int = 5) -> [Release] {
        var seen = Set<String>()
        var out: [Release] = []
        for r in all where r.stable && r.files.contains(where: { $0.os == "darwin" && $0.arch == arch && $0.kind == "archive" }) {
            if seen.insert(r.minor).inserted { out.append(r) }
            if out.count >= count { break }
        }
        return out
    }

    /// 下载、校验、解压到 root/go/<版本号>，返回安装目录
    public static func install(_ release: Release, root: String, mirror: DevMirror, cancel: CancelToken,
                               log: @escaping @Sendable (String) -> Void) async throws -> String {
        guard let file = release.files.first(where: { $0.os == "darwin" && $0.arch == arch && $0.kind == "archive" }) else {
            throw InstallError.notFound(L("\(release.version) 的 macOS 安装包"))
        }
        // 版本号和文件名都来自服务器的清单，下面要拼进安装目录、缓存里的文件名和下载地址
        guard Archive.isSafeName(release.number) else { throw InstallError.invalidName(Archive.printable(release.version)) }
        guard Archive.isSafeName(file.filename), let fileURL = URL(string: "\(mirror.goDownload)/\(file.filename)") else {
            throw InstallError.invalidName(Archive.printable(file.filename))
        }
        let dest = Paths.join(root, "go", release.number)
        guard !Paths.exists(dest) else { throw InstallError.exists(dest) }
        let tmp = URL(fileURLWithPath: Paths.join(Archive.cacheDirectory, file.filename))
        let downloaded = try await Downloader.download(fileURL, to: tmp, cancel: cancel, log: log)
        defer { try? FileManager.default.removeItem(at: downloaded) }
        log(L("校验 SHA-256"))
        guard try Archive.sha256(downloaded) == file.sha256 else { throw InstallError.checksum(file.filename) }
        if cancel.isCancelled { throw InstallError.cancelled }
        log(L("解压到 \(Paths.display(dest))"))
        try FileManager.default.createDirectory(atPath: Paths.join(root, "go"), withIntermediateDirectories: true)
        let extracted = try Archive.extract(downloaded, in: Paths.join(root, "go"))
        defer { try? FileManager.default.removeItem(atPath: Paths.parent(extracted)) }
        try FileManager.default.moveItem(atPath: extracted, toPath: dest)
        log(L("完成：\(Paths.display(Paths.join(dest, "bin/go")))"))
        return dest
    }
}

// MARK: - uv / rustup 的命令

public enum VersionCommands {
    /// Python（uv）可以安装的版本：大版本最新的几个
    public static func uvAvailable(env: LoginEnvironment) -> [String] {
        let r = env.run("uv", ["python", "list", "--only-downloads", "--output-format", "json"], timeout: 20)
        struct Item: Decodable { let version: String; let variant: String? }
        let items = (try? JSONDecoder().decode([Item].self, from: Data(r.stdout.utf8))) ?? []
        var seen = Set<String>()
        var out: [String] = []
        for i in items where (i.variant ?? "default") == "default" {
            let parts = i.version.split(separator: ".")
            guard parts.count >= 2, !i.version.contains("a"), !i.version.contains("b"), !i.version.contains("rc") else { continue }
            let minor = parts.prefix(2).joined(separator: ".")
            if seen.insert(minor).inserted { out.append(i.version) }
        }
        return Array(out.prefix(6))
    }

    public static func uvInstall(_ version: String) -> [String] { ["uv", "python", "install", version] }
    public static func uvInstallDefault(_ version: String) -> [String] { ["uv", "python", "install", "--default", version] }
    public static func uvUninstall(_ key: String) -> [String] { ["uv", "python", "uninstall", key] }

    public static func rustupInstall(_ name: String) -> [String] { ["rustup", "toolchain", "install", name, "--profile", "default"] }
    public static func rustupUninstall(_ name: String) -> [String] { ["rustup", "toolchain", "uninstall", name] }
    public static func rustupDefault(_ name: String) -> [String] { ["rustup", "default", name] }
    public static let rustupUpdate = ["rustup", "update"]

    public static func brewInstall(_ formula: String) -> [String] { ["brew", "install", formula] }
    public static func brewUninstall(_ formula: String) -> [String] { ["brew", "uninstall", formula] }
}
