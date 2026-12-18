import DafeiyuFanKit
import Foundation
import PomeloCore

// `dafeiyu fans`：风扇的只读状态。直接只读地读 SMC（转速、范围、是不是手动），
// 风扇控制服务的状态和模式读 App 记下来的（命令行不连服务，也不能改风扇；MCP 也没有改风扇的工具）。

enum FansCommand {
    static let usage = L("""
      fans                   风扇：每台的转速、最低 / 最高转速、是不是被接管了，风扇控制服务的状态和当前模式（只读，不能改转速）
    """)

    struct FanJSON: Encodable {
        let index: Int
        let rpm: Double
        let target: Double?
        let min: Double
        let max: Double
        /// 读到是手动（被某个程序接管了）；读不到时为 null
        let manual: Bool?
    }

    struct StatusJSON: Encodable {
        let schema = JSONOut.schema
        let fans: [FanJSON]
        /// 最热的 CPU / GPU 温度
        let hottest: Double?
        /// 你在 App 里选的模式（auto / quiet / balanced / performance / custom / manual）
        let selectedMode: String
        /// App 上次记下来的、真正在跑的模式（服务不能用时是 auto）
        let activeMode: String
        /// App 上次记下来的服务状态：enabled / requiresApproval / notInstalled / adHocBuild / missingFromBundle；App 没运行过时为 null
        let service: String?
        let serviceUpdatedAt: Date?
        /// 这个 App 包里有没有风扇控制服务
        let bundleHasHelper: Bool
        /// 读 SMC 出错时的原因
        let error: String?
    }

    static func run(json: Bool) {
        var fans: [FanReading] = []
        var hottest: Double?
        var problem: String?
        do {
            // 只读包装：写入一律拒绝
            let driver = SMCFanDriver(bus: ReadOnlySMCBus(try IOKitSMCBus()))
            fans = try driver.readFans()
            hottest = driver.hottestTemperature()
        } catch let e as FanControlError where e.code == .noFans {
            problem = nil
        } catch {
            let e = FanControlError(error)
            problem = e.code == .smcUnavailable ? L("打不开 SMC") : "\(e.code.rawValue) \(e.detail ?? "")"
        }
        let d = UserDefaults(suiteName: Brand.bundleID)
        let selected = d?.string(forKey: "fanMode") ?? FanMode.auto.rawValue
        let active = d?.string(forKey: "fanActiveMode") ?? FanMode.auto.rawValue
        let service = d?.string(forKey: "fanServiceState")
        let updated = d?.object(forKey: "fanStateUpdatedAt") as? Date
        let hasHelper = bundleHasHelper()

        if json {
            JSONOut.emit(StatusJSON(fans: fans.map { FanJSON(index: $0.index, rpm: $0.actual, target: $0.target, min: $0.min, max: $0.max, manual: $0.manual) },
                                    hottest: hottest, selectedMode: selected, activeMode: active, service: service,
                                    serviceUpdatedAt: updated, bundleHasHelper: hasHelper, error: problem))
            return
        }
        if let problem { print(L("读不了风扇：\(problem)")) }
        if fans.isEmpty, problem == nil { print(L("这台 Mac 没有风扇（被动散热）")) }
        for f in fans {
            var line = L("风扇 \(f.index + 1)  \(Int(f.actual.rounded())) RPM  范围 \(Int(f.min)) – \(Int(f.max))")
            if f.manual == true {
                line += L("  被接管，目标 \(f.target.map { "\(Int($0.rounded()))" } ?? "—") RPM")
            }
            print(line)
        }
        if let hottest { print(L("最热的 CPU / GPU：\(Int(hottest.rounded()))°C")) }
        print(L("模式：\(modeTitle(active))") + (selected != active ? L("（选的是\(modeTitle(selected))，服务不能用时先交给 macOS）") : ""))
        let when = updated.map { L("，\(RelativeDateTimeFormatter().localizedString(for: $0, relativeTo: Date()))记下的") } ?? ""
        print(L("风扇控制服务：\(serviceTitle(service, hasHelper: hasHelper))") + when)
    }

    static func modeTitle(_ raw: String) -> String {
        switch FanMode(rawValue: raw) ?? .auto {
        case .auto: return L("自动（macOS 控制）")
        case .quiet: return L("静音曲线")
        case .balanced: return L("均衡曲线")
        case .performance: return L("强力散热曲线")
        case .custom: return L("自定义曲线")
        case .manual: return L("手动")
        }
    }

    static func serviceTitle(_ raw: String?, hasHelper: Bool) -> String {
        switch raw {
        case "enabled": return L("已安装，可以使用")
        case "requiresApproval": return L("等你在 系统设置 › 通用 › 登录项与扩展 里允许")
        case "notInstalled": return L("还没安装（设置 › 风扇）")
        case "adHocBuild": return L("这个版本是临时签名的，不能安装")
        case "missingFromBundle": return L("这个构建里没有")
        default: return hasHelper ? L("不知道（App 还没运行过）") : L("这个构建里没有")
        }
    }

    /// 命令行在 App 里的位置是 Contents/Helpers/dafeiyu：看同一个 App 包里有没有服务的 plist 和可执行文件
    static func bundleHasHelper() -> Bool {
        guard let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return false }
        let contents = exe.deletingLastPathComponent().deletingLastPathComponent()
        let fm = FileManager.default
        return fm.fileExists(atPath: contents.appendingPathComponent("Library/LaunchDaemons/\(FanService.plistName)").path)
            && fm.isExecutableFile(atPath: contents.deletingLastPathComponent().appendingPathComponent(FanService.bundleProgram).path)
    }
}
