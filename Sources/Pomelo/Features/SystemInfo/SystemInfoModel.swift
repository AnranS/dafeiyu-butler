import AppKit
import Observation
import PomeloCore

/// “本机信息”页：这台电脑和系统的各种详细信息（硬件、系统、处理器、内存、显示器、存储、网络、安全状态、外设）。
///
/// 读分两步：进程内马上读得到的（几十毫秒）先显示出来；要起子进程的那部分（system_profiler 等，1 秒左右）读完再并进去，
/// 5 分钟内读过就不重读。页面看不见的时候什么都不做。
@MainActor
@Observable
final class SystemInfoModel {
    @ObservationIgnored unowned let app: AppModel

    private(set) var report: SysInfoReport?
    /// 要起子进程的那部分还在读
    private(set) var loading = false
    /// 序列号、UUID、网卡地址、IP、电脑名这些标识是不是全部显示出来。默认打码（截图、共享屏幕时不会带出去），选过之后记住
    var reveal: Bool {
        didSet { UserDefaults.standard.set(reveal, forKey: Self.revealKey) }
    }
    /// 单独点开看的那几行
    private(set) var revealed: Set<String> = []
    var search = ""
    /// 刚复制的那一行（那一行上显示一下对勾）；整份报告是 "report"
    private(set) var copied: String?

    @ObservationIgnored private var profile: SysInfoProfile?
    @ObservationIgnored private var profileDate: Date?
    @ObservationIgnored private var profileLoading = false
    @ObservationIgnored private var token = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    @ObservationIgnored private var copiedToken = 0
    /// 调试截图用示例数据（不读本机）
    @ObservationIgnored private var sample = false

    private static let revealKey = "sysInfoRevealIdentifiers"
    /// 慢的那部分多久之内不重读
    private static let profileLifetime: TimeInterval = 300

    init(app: AppModel) {
        self.app = app
        reveal = UserDefaults.standard.bool(forKey: Self.revealKey)
    }

    // MARK: 读

    /// 页面看得见 / 看不见了。看得见时每分钟把马上读得到的那部分重读一遍（已运行时间、网络地址、磁盘可用空间），
    /// 显示器插拔了全部重读；看不见就都停
    func setVisible(_ visible: Bool) {
        timer?.invalidate()
        timer = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        guard visible, !sample else { return }
        let stale = profileDate.map { Date().timeIntervalSince($0) > Self.profileLifetime } ?? true
        load(profile: stale)
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.load(profile: false) }
        }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        timer = t
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.load(profile: true) }
        }
    }

    /// ⌘R、“刷新”按钮：全部重读
    func refresh() {
        guard !sample else { return }
        load(profile: true)
    }

    private func load(profile wantProfile: Bool) {
        token += 1
        let token = token
        let cached = profile
        // 慢的那部分已经有一趟在读了就等它，不叠着再起一趟
        let reload = wantProfile && !profileLoading
        if reload {
            profileLoading = true
            loading = true
        }
        // 这个模型跟着 App 活到最后，直接拿着 self 就行
        Task.detached(priority: .userInitiated) {
            let live = SysInfoLive.read()
            let quick = SysInfo.report(live: live, profile: cached)
            await MainActor.run {
                guard token == self.token else { return }
                self.report = quick
            }
            guard reload else { return }
            let fresh = SysInfoProfile.load()
            let full = SysInfo.report(live: live, profile: fresh)
            await MainActor.run {
                self.profile = fresh
                self.profileDate = Date()
                self.profileLoading = false
                self.loading = false
                if token == self.token {
                    self.report = full
                } else {
                    // 这中间又读过一遍：拿新读到的重排
                    self.load(profile: false)
                }
            }
        }
    }

    // MARK: 显示 / 复制

    /// 这一行现在是不是原样显示：没有打码的东西、点了“显示标识”、或者单独点开了这一行
    func isRevealed(_ item: SysInfoItem) -> Bool { !item.hasMask || reveal || revealed.contains(item.key) }

    func toggleReveal(_ item: SysInfoItem) {
        if revealed.contains(item.key) { revealed.remove(item.key) } else { revealed.insert(item.key) }
    }

    /// 全部显示 / 全部打码（单独点开的那几行也收回去）
    func toggleRevealAll() {
        reveal.toggle()
        revealed = []
    }

    /// 现在显示的分类（按搜索词筛过；打着码的值搜不到，单独点开的那几行可以）
    var visibleSections: [SysInfoSection] {
        guard let report else { return [] }
        return report.filtered(search, titlesRevealed: reveal) { isRevealed($0) }
    }

    /// 复制一行的值。标识信息带上“敏感内容”的标记：剪贴板历史（大肥鱼管家自己的、别的剪贴板工具）不会记下来
    func copy(_ item: SysInfoItem) {
        write(item.value, concealed: item.hasMask)
        flash(item.key)
    }

    /// 复制整份报告（纯文本）。标识信息按现在页面上的样子：打着码的就是打着码的
    func copyReport() {
        guard let report else { return }
        // 单独点开的那几行也是原样复制出去的：只要带了标识，就标成“敏感内容”
        write(report.text(titlesRevealed: reveal) { isRevealed($0) }, concealed: reveal || !revealed.isEmpty)
        flash("report")
    }

    private func write(_ text: String, concealed: Bool) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if concealed { pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) }
    }

    private func flash(_ key: String) {
        copied = key
        copiedToken += 1
        let token = copiedToken
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            guard let self, token == self.copiedToken else { return }
            self.copied = nil
        }
    }

    // MARK: 示例数据

    /// 调试截图、官网截图用：一台不存在的电脑（不读本机，标识都是编的）
    func loadSample() {
        sample = true
        loading = false
        report = SysInfo.report(live: SysInfoSample.live, profile: SysInfoSample.profile)
    }
}

/// 示例数据：一台不存在的 Mac Studio。序列号、地址都是编的
enum SysInfoSample {
    static var live: SysInfoLive {
        let now = Date()
        let machine = SysInfoMachine(
            productName: "Mac Studio (2025)", modelIdentifier: "Mac16,9", chip: "Apple M4 Max", architecture: "arm64",
            memoryBytes: 64 << 30, serial: "F0RDEMO123", hardwareUUID: "00000000-1111-2222-3333-444455556666",
            physicalCores: 16, logicalCores: 16,
            coreGroups: [.init("Performance", 12), .init("Efficiency", 4)],
            caches: [.init(l1i: 192 << 10, l1d: 128 << 10, l2: 16 << 20), .init(l1i: 128 << 10, l1d: 64 << 10, l2: 4 << 20)],
            pageSize: 16384, swapTotal: 2 << 30, swapUsed: 512 << 20, rosettaInstalled: true)
        let system = SysInfoSystem(
            osVersion: "26.2", osBuild: "25C56", kernel: "Darwin 25.2.0", xnu: "xnu-12377.61.12~1",
            bootTime: now.addingTimeInterval(-3 * 86400 - 4 * 3600), bootVolume: "Macintosh HD",
            computerName: L("大肥鱼的 Mac Studio"), localHostName: "dafeiyu-studio.local", userFullName: L("大肥鱼"), userName: "dafeiyu",
            language: L10n.isEnglish ? "English" : "简体中文", region: L10n.isEnglish ? "China mainland" : "中国大陆",  // l10n:keep 示例数据
            timeZone: "Asia/Shanghai (GMT+8)",
            updates: ["AutomaticCheckEnabled": true, "AutomaticDownload": true, "AutomaticallyInstallMacOSUpdates": false,
                      "CriticalUpdateInstall": true],
            xprotectVersion: "5300")
        let displays = [
            SysInfoDisplay(id: 1, name: "Studio Display", isMain: true, pixelWidth: 5120, pixelHeight: 2880, pointWidth: 2560, pointHeight: 1440,
                           refreshRate: 60, widthMM: 597, heightMM: 336, colorProfile: "Display P3"),
            SysInfoDisplay(id: 2, name: "DELL U2723QE", pixelWidth: 2160, pixelHeight: 3840, pointWidth: 1080, pointHeight: 1920,
                           refreshRate: 60, rotation: 90, widthMM: 597, heightMM: 336, colorProfile: "DELL U2723QE"),
        ]
        let volumes = [
            VolumeInfo(name: "Macintosh HD", mountPath: "/", total: 994_662_584_320, free: 412_300_000_000, kind: .startup,
                       fileSystem: "apfs", connection: nil, isReadOnly: false, isEjectable: false),
            VolumeInfo(name: "Work SSD", mountPath: "/Volumes/Work SSD", total: 2_000_398_934_016, free: 1_204_000_000_000, kind: .external,
                       fileSystem: "apfs", connection: "USB", isReadOnly: false, isEjectable: true),
        ]
        let network = SysInfoNetwork(
            interfaces: [
                // l10n:keep 示例数据：接口的名字系统给什么就是什么
                SysInfoInterface(bsdName: "en0", displayName: L10n.isEnglish ? "Ethernet" : "以太网", type: "Ethernet", mac: "02:00:5e:10:00:01",
                                 ipv4: ["192.168.1.23"], netmask: "255.255.255.0", ipv6: ["fd00::1c2b:3a4d"], isUp: true, mtu: 1500,
                                 linkSpeed: 10_000_000_000),
                SysInfoInterface(bsdName: "en1", displayName: "Wi-Fi", type: "IEEE80211", mac: "02:00:5e:10:00:02",
                                 ipv4: ["192.168.1.24"], netmask: "255.255.255.0", isUp: true, mtu: 1500),
                // l10n:keep 示例数据
                SysInfoInterface(bsdName: "bridge0", displayName: L10n.isEnglish ? "Thunderbolt Bridge" : "雷雳网桥", type: "Bridge",
                                 mac: "02:00:5e:10:00:03", mtu: 1500),
            ],
            primaryInterface: "en0", router: "192.168.1.1", dns: ["192.168.1.1"],
            wifi: SysInfoWiFi(interface: "en1", powerOn: true, phyMode: 6, channel: 149, band: 2, width: 3, security: 11,
                              rssi: -52, noise: -92, transmitRate: 1200, countryCode: "CN"))
        let usb = [
            SysInfoUSBDevice(name: "USB3.1 Hub", vendor: "VIA Labs, Inc.", speed: 10_000_000_000, vendorID: 0x2109, productID: 0x0817,
                             isHub: true, locationID: 0x0110_0000),
            SysInfoUSBDevice(name: "Magic Keyboard", vendor: "Apple Inc.", speed: 12_000_000, vendorID: 0x05ac, productID: 0x029c,
                             locationID: 0x0111_0000),
            SysInfoUSBDevice(name: "Portable SSD T7", vendor: "Samsung", speed: 10_000_000_000, vendorID: 0x04e8, productID: 0x4001,
                             locationID: 0x0112_0000),
        ]
        return SysInfoLive(machine: machine, system: system, displays: displays, gpu: ("Apple M4 Max", 40), volumes: volumes,
                           network: network, usb: usb, now: now)
    }

    /// system_profiler 的样例（形状和真机的一样，值是编的）
    static var profile: SysInfoProfile {
        let json = """
        {"SPHardwareDataType":[{"machine_name":"Mac Studio","model_number":"MU963CH/A","boot_rom_version":"11881.61.3",
          "os_loader_version":"11881.61.3","activation_lock_status":"activation_lock_enabled","provisioning_UDID":"00006041-000A11112222801C"}],
         "SPSoftwareDataType":[{"system_integrity":"integrity_enabled"}],
         "SPMemoryDataType":[{"dimm_type":"LPDDR5","dimm_manufacturer":"Hynix"}],
         "SPiBridgeDataType":[{"ibridge_secure_boot":"Full Security","ibridge_sb_ssv":"Enabled"}],
         "SPFirewallDataType":[{"spfirewall_globalstate":"spfirewall_globalstate_limit_connections","spfirewall_stealthenabled":"No"}],
         "SPNVMeDataType":[{"_items":[{"device_model":"APPLE SSD AP1024Z","size_in_bytes":1000555581440,"device_revision":"1262.60.4",
          "smart_status":"Verified","spnvme_trim_support":"Yes","device_serial":"0ba0demo0000001e","detachable_drive":"no"}]}],
         "SPStorageDataType":[{"mount_point":"/","physical_drive":{"device_name":"APPLE SSD AP1024Z","medium_type":"ssd",
          "smart_status":"Verified","is_internal_disk":"yes"}},
          {"mount_point":"/Volumes/Work SSD","physical_drive":{"device_name":"Samsung Portable SSD T7","medium_type":"ssd",
          "is_internal_disk":"no"}}],
         "SPDisplaysDataType":[{"sppci_model":"Apple M4 Max","sppci_cores":"40","spdisplays_vendor":"sppci_vendor_Apple",
          "spdisplays_mtlgpufamilysupport":"spdisplays_metal4","spdisplays_ndrvs":[
           {"_spdisplays_displayID":"1","_spdisplays_display-year":"2024","_spdisplays_display-week":"18","_spdisplays_display-serial-number":"DEMO0001"},
           {"_spdisplays_displayID":"2","_spdisplays_display-year":"2023","_spdisplays_display-week":"41","_spdisplays_display-serial-number":"DEMO0002"}]}],
         "SPBluetoothDataType":[{"controller_properties":{"controller_state":"attrib_on","controller_chipset":"BCM_4388C2",
          "controller_firmwareVersion":"22.5.542.2811","controller_transport":"PCIe","controller_address":"02:00:5E:20:00:01"},
          "device_connected":[{"Magic Trackpad":{"device_minorType":"Trackpad","device_batteryLevelMain":"82%","device_firmwareVersion":"3.1.1",
            "device_address":"02:00:5E:20:00:02"}},
           {"AirPods Pro":{"device_minorType":"Headphones","device_batteryLevelLeft":"90%","device_batteryLevelRight":"88%",
            "device_batteryLevelCase":"64%","device_firmwareVersion":"7E93","device_address":"02:00:5E:20:00:03"}}],
          "device_not_connected":[{"MX Master 3S":{"device_minorType":"Mouse","device_address":"02:00:5E:20:00:04"}},
           {"WH-1000XM5":{"device_minorType":"Headset","device_address":"02:00:5E:20:00:05"}}]}],
         "SPThunderboltDataType":[
          {"_name":"thunderboltusb4_bus_1","receptacle_1_tag":{"receptacle_id_key":"2","current_speed_key":"Up to 40 Gb/s",
           "receptacle_status_key":"receptacle_no_devices_connected"}},
          {"_name":"thunderboltusb4_bus_0","receptacle_1_tag":{"receptacle_id_key":"1","current_speed_key":"40 Gb/s",
           "receptacle_status_key":"receptacle_connected"},"_items":[{"_name":"Studio Display","device_name_key":"Studio Display",
           "vendor_name_key":"Apple Inc.","mode_key":"thunderbolt_three","receptacle_upstream_ambiguous_tag":{"current_speed_key":"40 Gb/s"}}]}],
         "SPAudioDataType":[{"_items":[
          {"_name":"Studio Display Speakers","coreaudio_device_output":8,"coreaudio_device_srate":48000,
           "coreaudio_device_transport":"coreaudio_device_type_usb","coreaudio_default_audio_output_device":"spaudio_yes"},
          {"_name":"Studio Display Microphone","coreaudio_device_input":1,"coreaudio_device_srate":48000,
           "coreaudio_device_transport":"coreaudio_device_type_usb","coreaudio_default_audio_input_device":"spaudio_yes"},
          {"_name":"Mac Studio Speakers","coreaudio_device_output":2,"coreaudio_device_srate":48000,
           "coreaudio_device_transport":"coreaudio_device_type_builtin"}]}],
         "SPCameraDataType":[{"_name":"Studio Display Camera","spcamera_model-id":"Studio Display Camera"}]}
        """
        return SysInfoProfile(json: [Data(json.utf8)], fileVault: true, gatekeeper: true)
    }
}
