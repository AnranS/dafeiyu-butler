import AppKit
import Observation
import PomeloCore

/// 检查更新：读 GitHub 上最新发布的版本号，有新版本时在设置和菜单栏面板里提示，点一下打开下载页。
/// 只发一个不带任何个人信息的请求（User-Agent 只有 App 名和版本号）；一天最多请求一次，可在设置里关掉。
@MainActor
@Observable
final class UpdateChecker {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(version: String, page: URL)
        case failed
    }

    private(set) var state: State = .idle
    @ObservationIgnored unowned let app: AppModel
    @ObservationIgnored private var timer: Timer?

    static let latestAPI = URL(string: "https://api.github.com/repos/AnranS/dafeiyu-butler/releases/latest")!
    static let releasesPage = URL(string: "https://github.com/AnranS/dafeiyu-butler/releases/latest")!
    static var currentVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    init(app: AppModel) { self.app = app }

    var availableVersion: String? {
        if case .available(let v, _) = state { return v }
        return nil
    }

    var downloadPage: URL {
        if case .available(_, let page) = state { return page }
        return Self.releasesPage
    }

    /// 启动 1 分钟后看一次，之后每 6 小时看一次（距上次真正请求不到 20 小时就用上次的结果）
    func start() {
        guard Bundle.main.bundleIdentifier == Brand.bundleID else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.checkIfDue() }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
    }

    private func checkIfDue() {
        guard app.prefs.autoCheckUpdates else { return }
        let d = UserDefaults.standard
        if Date().timeIntervalSince1970 - d.double(forKey: "lastUpdateCheck") < 20 * 3600 {
            if let v = d.string(forKey: "latestKnownVersion"), VersionCompare.isNewer(v, than: Self.currentVersion),
               let page = d.string(forKey: "latestKnownPage").flatMap(URL.init(string:)) {
                state = .available(version: v, page: page)
            }
            return
        }
        check()
    }

    func check() {
        guard state != .checking else { return }
        state = .checking
        Task {
            var request = URLRequest(url: Self.latestAPI, timeoutInterval: 15)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("Dafeiyu/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = obj["tag_name"] as? String else {
                state = .failed
                return
            }
            let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            let page = (obj["html_url"] as? String).flatMap(URL.init(string:)) ?? Self.releasesPage
            let d = UserDefaults.standard
            d.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheck")
            d.set(version, forKey: "latestKnownVersion")
            d.set(page.absoluteString, forKey: "latestKnownPage")
            state = VersionCompare.isNewer(version, than: Self.currentVersion) ? .available(version: version, page: page) : .upToDate
        }
    }
}
