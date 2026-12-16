import ColorSync
import CoreGraphics
import CoreWLAN
import Foundation
import IOKit
import SystemConfiguration

// 不用起子进程、马上读得到的那部分：sysctl、IORegistry、显示器、网络接口、Wi-Fi、USB、电池。
// 读的函数只管把系统给的东西原样装进下面这些结构；怎么排成一行行在 SysInfoBuilder 里（那边是纯函数，好测）。

// MARK: - 小工具

enum Sysctl {
    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        let s = String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    /// 32 位、64 位的整数都认
    static func int(_ name: String) -> Int64? {
        var raw = [UInt8](repeating: 0, count: 8)
        var size = raw.count
        guard sysctlbyname(name, &raw, &size, nil, 0) == 0 else { return nil }
        switch size {
        case 4: return Int64(raw.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        case 8: return raw.withUnsafeBytes { $0.loadUnaligned(as: Int64.self) }
        default: return nil
        }
    }
}

enum IOReg {
    static func properties(_ entry: io_registry_entry_t) -> [String: Any] {
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return [:] }
        return (props?.takeRetainedValue() as? [String: Any]) ?? [:]
    }

    static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    /// 设备树里的字符串属性是带结尾 0 的一串字节
    static func string(_ value: Any?) -> String? {
        if let s = value as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        if let d = value as? Data {
            let s = String(decoding: d.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return s.isEmpty ? nil : s
        }
        return nil
    }

    /// 这一类服务的属性（每个服务一份）
    static func services(_ className: String) -> [[String: Any]] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var out: [[String: Any]] = []
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            var props = properties(service)
            var name = [CChar](repeating: 0, count: 128)
            if IORegistryEntryGetName(service, &name) == KERN_SUCCESS { props["__name"] = String(cString: name) }
            out.append(props)
            IOObjectRelease(service)
        }
        return out
    }

    static func entry(path: String) -> [String: Any]? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, path)
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        return properties(entry)
    }
}

// MARK: - 读到的东西

/// 硬件的基本情况
public struct SysInfoMachine: Sendable, Equatable {
    /// 设备树里的名字（“Mac Studio (M5 Ultra)”），只有 Apple 芯片的机器有
    public var productName: String?
    public var modelIdentifier: String
    public var chip: String
    public var architecture: String
    public var memoryBytes: Int64
    public var serial: String?
    public var hardwareUUID: String?
    public var physicalCores: Int
    public var logicalCores: Int
    /// 核心分几组、每组几个（系统给的名字：Super / Performance / Efficiency）。Intel 不分组，是空的
    public var coreGroups: [CoreGroup]
    /// 各级缓存（字节）：和 coreGroups 一一对应；Intel 只有一组
    public var caches: [CacheSet]
    /// Intel 的标称主频（Hz）
    public var frequencyHz: Int64?
    public var pageSize: Int64
    public var swapTotal: Int64
    public var swapUsed: Int64
    public var rosettaInstalled: Bool
    public var hasBattery: Bool

    public struct CoreGroup: Sendable, Equatable {
        /// hw.perflevelN.name：M5 Pro / Max / Ultra 是 Super + Performance，以前的芯片是 Performance + Efficiency
        public var name: String
        public var count: Int
        public init(_ name: String, _ count: Int) {
            self.name = name
            self.count = count
        }

        public var title: String { SysInfoMachine.coreGroupTitle(name) }
    }

    /// “超级核”“性能核”“能效核”；不认得的名字原样显示
    public static func coreGroupTitle(_ name: String) -> String { CPUInfo.tierTitle(name) }

    public struct CacheSet: Sendable, Equatable {
        public var l1i: Int64, l1d: Int64, l2: Int64, l3: Int64
        public init(l1i: Int64 = 0, l1d: Int64 = 0, l2: Int64 = 0, l3: Int64 = 0) {
            self.l1i = l1i
            self.l1d = l1d
            self.l2 = l2
            self.l3 = l3
        }
        public var isEmpty: Bool { l1i == 0 && l1d == 0 && l2 == 0 && l3 == 0 }
    }

    public init(productName: String? = nil, modelIdentifier: String, chip: String, architecture: String = "arm64",
                memoryBytes: Int64, serial: String? = nil, hardwareUUID: String? = nil, physicalCores: Int, logicalCores: Int,
                coreGroups: [CoreGroup] = [], caches: [CacheSet] = [], frequencyHz: Int64? = nil,
                pageSize: Int64 = 16384, swapTotal: Int64 = 0, swapUsed: Int64 = 0, rosettaInstalled: Bool = false,
                hasBattery: Bool = false) {
        self.productName = productName
        self.modelIdentifier = modelIdentifier
        self.chip = chip
        self.architecture = architecture
        self.memoryBytes = memoryBytes
        self.serial = serial
        self.hardwareUUID = hardwareUUID
        self.physicalCores = physicalCores
        self.logicalCores = logicalCores
        self.coreGroups = coreGroups
        self.caches = caches
        self.frequencyHz = frequencyHz
        self.pageSize = pageSize
        self.swapTotal = swapTotal
        self.swapUsed = swapUsed
        self.rosettaInstalled = rosettaInstalled
        self.hasBattery = hasBattery
    }
}

/// 系统软件
public struct SysInfoSystem: Sendable, Equatable {
    /// “27.2.1”
    public var osVersion: String
    public var osBuild: String
    /// “Darwin 27.2.0”
    public var kernel: String
    /// “xnu-12345.1.2~3”
    public var xnu: String?
    public var bootTime: Date?
    public var safeBoot: Bool
    public var bootVolume: String
    public var computerName: String?
    public var localHostName: String?
    public var userFullName: String
    public var userName: String
    /// “简体中文”“English”
    public var language: String?
    public var region: String?
    public var timeZone: String
    /// 自动更新的几个开关（读不到的不出现）
    public var updates: [String: Bool]
    public var xprotectVersion: String?

    public init(osVersion: String, osBuild: String, kernel: String, xnu: String? = nil, bootTime: Date? = nil, safeBoot: Bool = false,
                bootVolume: String, computerName: String? = nil, localHostName: String? = nil, userFullName: String, userName: String,
                language: String? = nil, region: String? = nil, timeZone: String, updates: [String: Bool] = [:],
                xprotectVersion: String? = nil) {
        self.osVersion = osVersion
        self.osBuild = osBuild
        self.kernel = kernel
        self.xnu = xnu
        self.bootTime = bootTime
        self.safeBoot = safeBoot
        self.bootVolume = bootVolume
        self.computerName = computerName
        self.localHostName = localHostName
        self.userFullName = userFullName
        self.userName = userName
        self.language = language
        self.region = region
        self.timeZone = timeZone
        self.updates = updates
        self.xprotectVersion = xprotectVersion
    }
}

public struct SysInfoDisplay: Sendable, Equatable {
    public var id: UInt32
    public var name: String
    public var isBuiltin: Bool
    public var isMain: Bool
    /// 实际的像素
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// 界面按多大来排（“看起来像”）
    public var pointWidth: Int
    public var pointHeight: Int
    public var refreshRate: Double
    public var rotation: Double
    /// 物理尺寸（毫米）；读不到是 0
    public var widthMM: Double
    public var heightMM: Double
    public var colorProfile: String?
    /// 镜像着另一台显示器
    public var isMirror: Bool

    public init(id: UInt32, name: String, isBuiltin: Bool = false, isMain: Bool = false, pixelWidth: Int, pixelHeight: Int,
                pointWidth: Int, pointHeight: Int, refreshRate: Double = 0, rotation: Double = 0, widthMM: Double = 0,
                heightMM: Double = 0, colorProfile: String? = nil, isMirror: Bool = false) {
        self.id = id
        self.name = name
        self.isBuiltin = isBuiltin
        self.isMain = isMain
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.pointWidth = pointWidth
        self.pointHeight = pointHeight
        self.refreshRate = refreshRate
        self.rotation = rotation
        self.widthMM = widthMM
        self.heightMM = heightMM
        self.colorProfile = colorProfile
        self.isMirror = isMirror
    }
}

public struct SysInfoWiFi: Sendable, Equatable {
    public var interface: String
    public var powerOn: Bool
    /// 没给定位权限时系统不给名字
    public var ssid: String?
    /// 802.11 的哪一代：1 a，2 b，3 g，4 n，5 ac，6 ax，7 be
    public var phyMode: Int
    public var channel: Int
    /// 1 = 2.4 GHz，2 = 5 GHz，3 = 6 GHz
    public var band: Int
    /// 1 = 20 MHz，2 = 40，3 = 80，4 = 160，5 = 320
    public var width: Int
    public var security: Int
    public var rssi: Int
    public var noise: Int
    /// Mb/s
    public var transmitRate: Double
    public var countryCode: String?

    public init(interface: String, powerOn: Bool, ssid: String? = nil, phyMode: Int = 0, channel: Int = 0, band: Int = 0, width: Int = 0,
                security: Int = -1, rssi: Int = 0, noise: Int = 0, transmitRate: Double = 0, countryCode: String? = nil) {
        self.interface = interface
        self.powerOn = powerOn
        self.ssid = ssid
        self.phyMode = phyMode
        self.channel = channel
        self.band = band
        self.width = width
        self.security = security
        self.rssi = rssi
        self.noise = noise
        self.transmitRate = transmitRate
        self.countryCode = countryCode
    }
}

public struct SysInfoInterface: Sendable, Equatable {
    /// en0
    public var bsdName: String
    /// “Wi-Fi”“以太网”；系统设置里没有这个端口（VPN、虚拟机的桥）时是 nil
    public var displayName: String?
    /// SystemConfiguration 的接口类型：IEEE80211、Ethernet、Bridge……
    public var type: String?
    public var mac: String?
    public var ipv4: [String]
    public var netmask: String?
    /// 不含 fe80 开头的本地链路地址
    public var ipv6: [String]
    public var isUp: Bool
    public var mtu: Int
    /// 协商出来的速率（bit/s）；Wi-Fi 的看 SysInfoWiFi.transmitRate
    public var linkSpeed: Double

    public init(bsdName: String, displayName: String? = nil, type: String? = nil, mac: String? = nil, ipv4: [String] = [],
                netmask: String? = nil, ipv6: [String] = [], isUp: Bool = false, mtu: Int = 0, linkSpeed: Double = 0) {
        self.bsdName = bsdName
        self.displayName = displayName
        self.type = type
        self.mac = mac
        self.ipv4 = ipv4
        self.netmask = netmask
        self.ipv6 = ipv6
        self.isUp = isUp
        self.mtu = mtu
        self.linkSpeed = linkSpeed
    }

    public var hasAddress: Bool { !ipv4.isEmpty || !ipv6.isEmpty }
}

public struct SysInfoNetwork: Sendable, Equatable {
    public var interfaces: [SysInfoInterface]
    public var primaryInterface: String?
    public var router: String?
    public var dns: [String]
    public var wifi: SysInfoWiFi?

    public init(interfaces: [SysInfoInterface] = [], primaryInterface: String? = nil, router: String? = nil, dns: [String] = [],
                wifi: SysInfoWiFi? = nil) {
        self.interfaces = interfaces
        self.primaryInterface = primaryInterface
        self.router = router
        self.dns = dns
        self.wifi = wifi
    }
}

public struct SysInfoUSBDevice: Sendable, Equatable {
    public var name: String
    public var vendor: String?
    /// bit/s；读不到是 0
    public var speed: Double
    public var vendorID: Int?
    public var productID: Int?
    public var isHub: Bool
    public var locationID: UInt32

    public init(name: String, vendor: String? = nil, speed: Double = 0, vendorID: Int? = nil, productID: Int? = nil,
                isHub: Bool = false, locationID: UInt32 = 0) {
        self.name = name
        self.vendor = vendor
        self.speed = speed
        self.vendorID = vendorID
        self.productID = productID
        self.isHub = isHub
        self.locationID = locationID
    }
}

/// 马上读得到的全部
public struct SysInfoLive: Sendable {
    public var machine: SysInfoMachine
    public var system: SysInfoSystem
    public var displays: [SysInfoDisplay]
    public var gpu: (name: String, cores: Int?)?
    public var volumes: [VolumeInfo]
    public var network: SysInfoNetwork
    public var usb: [SysInfoUSBDevice]
    /// AppleSmartBattery 的属性（台式机没有）。只留了下面要用的几项，都是数字 / 字符串 / 布尔
    public var battery: [String: SysInfoValue]?
    public var lowPowerMode: Bool
    public var now: Date

    public init(machine: SysInfoMachine, system: SysInfoSystem, displays: [SysInfoDisplay] = [], gpu: (name: String, cores: Int?)? = nil,
                volumes: [VolumeInfo] = [], network: SysInfoNetwork = SysInfoNetwork(), usb: [SysInfoUSBDevice] = [],
                battery: [String: SysInfoValue]? = nil, lowPowerMode: Bool = false, now: Date = Date()) {
        self.machine = machine
        self.system = system
        self.displays = displays
        self.gpu = gpu
        self.volumes = volumes
        self.network = network
        self.usb = usb
        self.battery = battery
        self.lowPowerMode = lowPowerMode
        self.now = now
    }
}

/// 电池属性里用得到的几种值
public enum SysInfoValue: Sendable, Equatable {
    case int(Int)
    case bool(Bool)
    case string(String)

    public var intValue: Int? { if case .int(let v) = self { return v } else { return nil } }
    public var boolValue: Bool? {
        switch self {
        case .bool(let v): return v
        case .int(let v): return v != 0
        case .string: return nil
        }
    }
    public var stringValue: String? { if case .string(let v) = self { return v } else { return nil } }
}

// MARK: - 读

public extension SysInfoLive {
    /// 读一遍。全是进程内的调用，整个下来几十毫秒；不要在主线程上调（IORegistry、ColorSync 偶尔会慢）
    static func read() -> SysInfoLive {
        let battery = readBattery()
        return SysInfoLive(machine: readMachine(hasBattery: battery != nil), system: readSystem(), displays: readDisplays(),
                           gpu: GPUReader.read().map { ($0.name, $0.cores) }, volumes: Volumes.mounted(),
                           network: readNetwork(), usb: readUSB(), battery: battery,
                           lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    // MARK: 硬件

    static func readMachine(hasBattery: Bool) -> SysInfoMachine {
        let cpu = CPUInfo.current
        let platform = IOReg.services("IOPlatformExpertDevice").first ?? [:]
        let product = IOReg.entry(path: "IODeviceTree:/product") ?? [:]
        var caches: [SysInfoMachine.CacheSet] = []
        var groups: [SysInfoMachine.CoreGroup] = []
        for level in 0..<Int(min(8, Sysctl.int("hw.nperflevels") ?? 0)) {
            let p = "hw.perflevel\(level)."
            guard let count = Sysctl.int(p + "physicalcpu"), count > 0 else { continue }
            groups.append(SysInfoMachine.CoreGroup(Sysctl.string(p + "name") ?? (level == 0 ? "Performance" : "Efficiency"), Int(count)))
            // 缓存和分组一一对应：读不到的也占一个位置
            caches.append(SysInfoMachine.CacheSet(l1i: Sysctl.int(p + "l1icachesize") ?? 0, l1d: Sysctl.int(p + "l1dcachesize") ?? 0,
                                                  l2: Sysctl.int(p + "l2cachesize") ?? 0, l3: Sysctl.int(p + "l3cachesize") ?? 0))
        }
        // 只有一组的（Intel，或者虚拟机）不用分开说
        if groups.count < 2 { groups = [] }
        if groups.isEmpty { caches = [] }
        if caches.isEmpty {
            // Intel：不分性能核 / 能效核
            let set = SysInfoMachine.CacheSet(l1i: Sysctl.int("hw.l1icachesize") ?? 0, l1d: Sysctl.int("hw.l1dcachesize") ?? 0,
                                              l2: Sysctl.int("hw.l2cachesize") ?? 0, l3: Sysctl.int("hw.l3cachesize") ?? 0)
            if !set.isEmpty { caches.append(set) }
        }
        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        let hasSwap = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0
        var uts = utsname()
        uname(&uts)
        let machine = withUnsafeBytes(of: &uts.machine) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
        return SysInfoMachine(
            productName: IOReg.string(product["product-name"]),
            modelIdentifier: Sysctl.string("hw.model") ?? IOReg.string(platform["model"]) ?? "Mac",
            chip: cpu.model.isEmpty ? (IOReg.string(product["product-soc-name"]) ?? machine) : cpu.model,
            architecture: machine,
            memoryBytes: Sysctl.int("hw.memsize") ?? Int64(ProcessInfo.processInfo.physicalMemory),
            serial: IOReg.string(platform["IOPlatformSerialNumber"]),
            hardwareUUID: IOReg.string(platform["IOPlatformUUID"]),
            physicalCores: Int(Sysctl.int("hw.physicalcpu") ?? Int64(cpu.logicalCores)),
            logicalCores: Int(Sysctl.int("hw.logicalcpu") ?? Int64(cpu.logicalCores)),
            coreGroups: groups, caches: caches, frequencyHz: Sysctl.int("hw.cpufrequency"),
            pageSize: Sysctl.int("hw.pagesize") ?? 0,
            swapTotal: hasSwap ? Int64(swap.xsu_total) : 0, swapUsed: hasSwap ? Int64(swap.xsu_used) : 0,
            rosettaInstalled: FileManager.default.fileExists(atPath: "/Library/Apple/usr/libexec/oah/libRosettaRuntime"),
            hasBattery: hasBattery)
    }

    // MARK: 系统

    static func readSystem() -> SysInfoSystem {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let version = v.patchVersion > 0 ? "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)" : "\(v.majorVersion).\(v.minorVersion)"
        var boot = timeval()
        var bootSize = MemoryLayout<timeval>.size
        let hasBoot = sysctlbyname("kern.boottime", &boot, &bootSize, nil, 0) == 0 && boot.tv_sec > 0
        let store = SCDynamicStoreCreate(nil, "dafeiyu-sysinfo" as CFString, nil, nil)
        // 语言、地区的名字按界面语言说（界面是中文就说“简体中文”，不跟着系统语言走）
        let locale = Locale(identifier: L10n.isEnglish ? "en_US" : "zh_Hans_CN")
        // 系统的语言要读全局设置：App 自己选了界面语言时，Locale.preferredLanguages 给的是 App 的那个
        let systemLanguages = CFPreferencesCopyValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication,
                                                     kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String]
        let languageID = systemLanguages?.first ?? Locale.preferredLanguages.first
        // 自动更新的开关在 /Library/Preferences 里，谁都读得到；没写过的键不出现（各版本默认值不一样，不猜）
        var updates: [String: Bool] = [:]
        for key in ["AutomaticCheckEnabled", "AutomaticDownload", "AutomaticallyInstallMacOSUpdates", "CriticalUpdateInstall"] {
            if let value = CFPreferencesCopyValue(key as CFString, "/Library/Preferences/com.apple.SoftwareUpdate" as CFString,
                                                  kCFPreferencesAnyUser, kCFPreferencesCurrentHost) as? Bool {
                updates[key] = value
            }
        }
        let xprotect = ["/Library/Apple/System/Library/CoreServices/XProtect.bundle", "/var/protected/xprotect/XProtect.bundle"]
            .compactMap { Bundle(path: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }.first
        return SysInfoSystem(
            osVersion: version, osBuild: Sysctl.string("kern.osversion") ?? "",
            kernel: [Sysctl.string("kern.ostype"), Sysctl.string("kern.osrelease")].compactMap { $0 }.joined(separator: " "),
            xnu: Sysctl.string("kern.version").flatMap(xnuVersion),
            bootTime: hasBoot ? Date(timeIntervalSince1970: Double(boot.tv_sec) + Double(boot.tv_usec) / 1_000_000) : nil,
            safeBoot: (Sysctl.int("kern.safeboot") ?? 0) != 0,
            bootVolume: DiskInfo.current(includePurgeable: false).volumeName,
            computerName: store.flatMap { SCDynamicStoreCopyComputerName($0, nil) as String? },
            localHostName: store.flatMap { SCDynamicStoreCopyLocalHostName($0) as String? }.map { $0 + ".local" },
            userFullName: NSFullUserName(), userName: NSUserName(),
            language: languageID.flatMap { locale.localizedString(forIdentifier: $0) ?? $0 },
            region: Locale.current.region.flatMap { locale.localizedString(forRegionCode: $0.identifier) ?? $0.identifier },
            timeZone: timeZoneText(TimeZone.current), updates: updates, xprotectVersion: xprotect)
    }

    /// 内核版本那一长串里的 xnu 版本号
    static func xnuVersion(_ kernelVersion: String) -> String? {
        guard let range = kernelVersion.range(of: #"xnu-[0-9][0-9A-Za-z.~]*"#, options: .regularExpression) else { return nil }
        return String(kernelVersion[range])
    }

    /// “Asia/Shanghai (GMT+8)”
    static func timeZoneText(_ zone: TimeZone, at date: Date = Date()) -> String {
        let seconds = zone.secondsFromGMT(for: date)
        let hours = abs(seconds) / 3600, minutes = abs(seconds) % 3600 / 60
        let offset = "GMT\(seconds < 0 ? "-" : "+")\(hours)" + (minutes > 0 ? String(format: ":%02d", minutes) : "")
        return "\(zone.identifier) (\(offset))"
    }

    // MARK: 显示器

    static func readDisplays() -> [SysInfoDisplay] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(32, &ids, &count) == .success else { return [] }
        var out: [SysInfoDisplay] = []
        for id in ids.prefix(Int(count)) {
            let mode = CGDisplayCopyDisplayMode(id)
            let builtin = CGDisplayIsBuiltin(id) != 0
            let size = CGDisplayScreenSize(id)
            var profileName: String?
            if let profile = ColorSyncProfileCreateWithDisplayID(id)?.takeRetainedValue(),
               let description = ColorSyncProfileCopyDescriptionString(profile)?.takeRetainedValue() as String?, !description.isEmpty {
                profileName = description
            }
            let mirror = CGDisplayIsInMirrorSet(id) != 0 && CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay
            out.append(SysInfoDisplay(
                id: id, name: DisplayBrightnessService.productName(of: id) ?? (builtin ? L("内建显示器") : L("显示器 \(id)")),
                isBuiltin: builtin, isMain: CGDisplayIsMain(id) != 0,
                pixelWidth: mode?.pixelWidth ?? Int(CGDisplayPixelsWide(id)), pixelHeight: mode?.pixelHeight ?? Int(CGDisplayPixelsHigh(id)),
                pointWidth: mode?.width ?? Int(CGDisplayPixelsWide(id)), pointHeight: mode?.height ?? Int(CGDisplayPixelsHigh(id)),
                refreshRate: mode?.refreshRate ?? 0, rotation: CGDisplayRotation(id),
                widthMM: Double(size.width), heightMM: Double(size.height), colorProfile: profileName, isMirror: mirror))
        }
        return out.sorted { ($0.isMain ? 0 : 1, $0.id) < ($1.isMain ? 0 : 1, $1.id) }
    }

    // MARK: 网络

    static func readNetwork() -> SysInfoNetwork {
        struct Addresses { var v4: [String] = []; var mask: String?; var v6: [String] = []; var up = false; var mac: String? }
        var byName: [String: Addresses] = [:]
        var order: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0 {
            defer { freeifaddrs(list) }
            var cursor = list
            while let entry = cursor {
                defer { cursor = entry.pointee.ifa_next }
                let name = String(cString: entry.pointee.ifa_name)
                if byName[name] == nil {
                    byName[name] = Addresses()
                    order.append(name)
                }
                let flags = Int32(entry.pointee.ifa_flags)
                if flags & IFF_UP != 0 && flags & IFF_RUNNING != 0 { byName[name]?.up = true }
                guard let address = entry.pointee.ifa_addr else { continue }
                switch Int32(address.pointee.sa_family) {
                case AF_INET:
                    if let text = numericHost(address) { byName[name]?.v4.append(text) }
                    if byName[name]?.mask == nil, let mask = entry.pointee.ifa_netmask { byName[name]?.mask = numericHost(mask) }
                case AF_INET6:
                    // 去掉 %en0 这种作用域后缀；fe80 开头的本地链路地址每个接口都有，不列
                    if let text = numericHost(address)?.split(separator: "%").first.map(String.init), !text.lowercased().hasPrefix("fe80") {
                        byName[name]?.v6.append(text)
                    }
                default: break
                }
            }
        }
        let links = linkInfo()
        var interfaces: [SysInfoInterface] = []
        var seen = Set<String>()
        // 系统设置里列着的硬件端口（Wi-Fi、以太网、雷雳网桥、手机热点）
        for port in (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface]) ?? [] {
            guard let bsd = SCNetworkInterfaceGetBSDName(port) as String?, seen.insert(bsd).inserted else { continue }
            let a = byName[bsd] ?? Addresses()
            interfaces.append(SysInfoInterface(
                bsdName: bsd, displayName: SCNetworkInterfaceGetLocalizedDisplayName(port) as String?,
                type: SCNetworkInterfaceGetInterfaceType(port) as String?,
                mac: SCNetworkInterfaceGetHardwareAddressString(port) as String?,
                ipv4: a.v4, netmask: a.mask, ipv6: a.v6, isUp: a.up, mtu: links[bsd]?.mtu ?? 0, linkSpeed: links[bsd]?.speed ?? 0))
        }
        // 其他带着 IPv4 地址的接口：VPN（utun）、虚拟机和容器的桥
        for name in order where !seen.contains(name) && name != "lo0" {
            guard let a = byName[name], !a.v4.isEmpty else { continue }
            interfaces.append(SysInfoInterface(bsdName: name, ipv4: a.v4, netmask: a.mask, ipv6: a.v6, isUp: a.up,
                                               mtu: links[name]?.mtu ?? 0, linkSpeed: 0))
        }
        var network = SysInfoNetwork(interfaces: interfaces)
        if let store = SCDynamicStoreCreate(nil, "dafeiyu-sysinfo" as CFString, nil, nil) {
            if let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any] {
                network.primaryInterface = global["PrimaryInterface"] as? String
                network.router = global["Router"] as? String
            }
            if let dns = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any] {
                network.dns = dns["ServerAddresses"] as? [String] ?? []
            }
        }
        network.wifi = readWiFi()
        return network
    }

    private static func numericHost(_ address: UnsafePointer<sockaddr>) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        let text = String(cString: host)
        return text.isEmpty ? nil : text
    }

    /// 每个接口的 MTU 和协商速率。getifaddrs 里的速率是 32 位的，10 Gb/s 的网卡会溢出，所以走 NET_RT_IFLIST2 拿 64 位的
    private static func linkInfo() -> [String: (mtu: Int, speed: Double)] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return [:] }
        length += 4096
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: length, alignment: 8)
        defer { buffer.deallocate() }
        guard sysctl(&mib, 6, buffer, &length, nil, 0) == 0 else { return [:] }
        var out: [String: (mtu: Int, speed: Double)] = [:]
        var offset = 0
        while offset + MemoryLayout<if_msghdr>.size <= length {
            let header = (buffer + offset).loadUnaligned(as: if_msghdr.self)
            let messageLength = Int(header.ifm_msglen)
            if messageLength <= 0 { break }
            if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                let h2 = (buffer + offset).loadUnaligned(as: if_msghdr2.self)
                var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
                if if_indextoname(UInt32(h2.ifm_index), &name) != nil {
                    out[String(cString: name)] = (Int(h2.ifm_data.ifi_mtu), Double(h2.ifm_data.ifi_baudrate))
                }
            }
            offset += messageLength
        }
        return out
    }

    static func readWiFi() -> SysInfoWiFi? {
        guard let w = CWWiFiClient.shared().interface(), let name = w.interfaceName else { return nil }
        let channel = w.wlanChannel()
        return SysInfoWiFi(interface: name, powerOn: w.powerOn(), ssid: w.ssid(), phyMode: w.activePHYMode().rawValue,
                           channel: channel?.channelNumber ?? 0, band: channel?.channelBand.rawValue ?? 0,
                           width: channel?.channelWidth.rawValue ?? 0, security: w.security().rawValue,
                           rssi: w.rssiValue(), noise: w.noiseMeasurement(), transmitRate: w.transmitRate(),
                           countryCode: w.countryCode())
    }

    // MARK: USB

    static func readUSB() -> [SysInfoUSBDevice] {
        IOReg.services("IOUSBHostDevice").compactMap { usbDevice(from: $0) }.sorted { $0.locationID < $1.locationID }
    }

    /// IOUSBHostDevice 的属性 → 一个设备；主机自己的根集线器不算
    static func usbDevice(from p: [String: Any]) -> SysInfoUSBDevice? {
        func text(_ keys: String...) -> String? { keys.lazy.compactMap { IOReg.string(p[$0]) }.first }
        func number(_ key: String) -> Int? { (p[key] as? NSNumber)?.intValue }
        let name = text("USB Product Name", "kUSBProductString", "__name") ?? "USB"
        let deviceClass = number("bDeviceClass") ?? 0
        let location = UInt32(truncatingIfNeeded: number("locationID") ?? 0)
        // 根集线器：接在主机控制器上的那一个，位置号后面几段全是 0
        if deviceClass == 9 && location & 0x00FF_FFFF == 0 { return nil }
        if name.localizedCaseInsensitiveContains("Root Hub") { return nil }
        var speed = (p["UsbLinkSpeed"] as? NSNumber)?.doubleValue ?? 0
        if speed <= 0, let code = number("Device Speed") { speed = usbSpeed(code: code) }
        return SysInfoUSBDevice(name: name, vendor: text("USB Vendor Name", "kUSBVendorString"), speed: speed,
                                vendorID: number("idVendor"), productID: number("idProduct"), isHub: deviceClass == 9,
                                locationID: location)
    }

    /// IOUSBHostFamily 的速度档位 → bit/s
    static func usbSpeed(code: Int) -> Double {
        switch code {
        case 0: return 1_500_000
        case 1: return 12_000_000
        case 2: return 480_000_000
        case 3: return 5_000_000_000
        case 4: return 10_000_000_000
        case 5: return 20_000_000_000
        default: return 0
        }
    }

    // MARK: 电池

    /// AppleSmartBattery 里要用的几项。台式机没有这个服务，返回 nil
    static func readBattery() -> [String: SysInfoValue]? {
        guard let raw = IOReg.services("AppleSmartBattery").first else { return nil }
        return batteryValues(from: raw)
    }

    static func batteryValues(from raw: [String: Any]) -> [String: SysInfoValue]? {
        if let installed = raw["BatteryInstalled"] as? Bool, !installed { return nil }
        var out: [String: SysInfoValue] = [:]
        let numbers = ["CycleCount", "DesignCapacity", "AppleRawMaxCapacity", "NominalChargeCapacity", "MaxCapacity", "CurrentCapacity",
                       "AppleRawCurrentCapacity", "Temperature", "Voltage", "Amperage", "TimeRemaining", "DesignCycleCount9C"]
        for key in numbers {
            if let n = raw[key] as? NSNumber { out[key] = .int(n.intValue) }
        }
        for key in ["IsCharging", "ExternalConnected", "FullyCharged"] {
            if let b = raw[key] as? Bool { out[key] = .bool(b) }
        }
        for key in ["Serial", "BatterySerialNumber", "DeviceName"] {
            if let s = IOReg.string(raw[key]) { out[key] = .string(s) }
        }
        if let adapter = raw["AdapterDetails"] as? [String: Any] {
            if let watts = adapter["Watts"] as? NSNumber { out["AdapterWatts"] = .int(watts.intValue) }
            if let name = IOReg.string(adapter["Name"]) ?? IOReg.string(adapter["Description"]) { out["AdapterName"] = .string(name) }
        }
        return out.isEmpty ? nil : out
    }
}
