import Foundation
import XCTest
@testable import PomeloCore

/// “本机信息”：把读到的东西排成一行行、system_profiler 的解析、打码、搜索、导出。
/// 样例数据都是编的（一台不存在的电脑），不含任何真机的序列号、地址、名字
final class SysInfoTests: XCTestCase {
    // MARK: 造数据

    func machine(groups: [SysInfoMachine.CoreGroup] = [.init("Performance", 12), .init("Efficiency", 4)]) -> SysInfoMachine {
        SysInfoMachine(productName: "Mac Studio (2025)", modelIdentifier: "Mac16,9", chip: "Apple M4 Max", architecture: "arm64",
                       memoryBytes: 64 << 30, serial: "F0RTEST123", hardwareUUID: "00000000-1111-2222-3333-444455556666",
                       physicalCores: 16, logicalCores: 16, coreGroups: groups,
                       caches: [.init(l1i: 192 << 10, l1d: 128 << 10, l2: 16 << 20), .init(l1i: 128 << 10, l1d: 64 << 10, l2: 4 << 20)],
                       pageSize: 16384, swapTotal: 2 << 30, swapUsed: 1 << 30, rosettaInstalled: true)
    }

    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func system() -> SysInfoSystem {
        SysInfoSystem(osVersion: "26.2", osBuild: "25C56", kernel: "Darwin 25.2.0", xnu: "xnu-12377.61.12~1",
                      bootTime: now.addingTimeInterval(-(3 * 86400 + 4 * 3600 + 120)), bootVolume: "Macintosh HD",
                      computerName: "Test Mac", localHostName: "test-mac.local", userFullName: "Test User", userName: "tester",
                      language: "简体中文", region: "中国大陆", timeZone: "Asia/Shanghai (GMT+8)",
                      updates: ["AutomaticCheckEnabled": true, "AutomaticallyInstallMacOSUpdates": false], xprotectVersion: "5300")
    }

    func live() -> SysInfoLive {
        SysInfoLive(
            machine: machine(), system: system(),
            displays: [SysInfoDisplay(id: 1, name: "Studio Display", isMain: true, pixelWidth: 5120, pixelHeight: 2880, pointWidth: 2560,
                                      pointHeight: 1440, refreshRate: 60, widthMM: 597, heightMM: 336, colorProfile: "Display P3")],
            gpu: ("Apple M4 Max", 40),
            volumes: [VolumeInfo(name: "Macintosh HD", mountPath: "/", total: 994_662_584_320, free: 412_300_000_000, kind: .startup,
                                 fileSystem: "apfs")],
            network: SysInfoNetwork(
                interfaces: [
                    SysInfoInterface(bsdName: "en0", displayName: "Ethernet", type: "Ethernet", mac: "02:00:5e:10:00:01",
                                     ipv4: ["192.168.1.23"], netmask: "255.255.255.0", ipv6: ["fd00::1"], isUp: true, mtu: 1500,
                                     linkSpeed: 10_000_000_000),
                    SysInfoInterface(bsdName: "en1", displayName: "Wi-Fi", type: "IEEE80211", mac: "02:00:5e:10:00:02", mtu: 1500),
                    SysInfoInterface(bsdName: "en5", displayName: "Thunderbolt 1", type: "Ethernet", mac: "02:00:5e:10:00:03"),
                    SysInfoInterface(bsdName: "utun4", ipv4: ["10.8.0.2"], netmask: "255.255.255.0", isUp: true, mtu: 1280),
                ],
                primaryInterface: "en0", router: "192.168.1.1", dns: ["192.168.1.1", "1.1.1.1"],
                wifi: SysInfoWiFi(interface: "en1", powerOn: true)),
            usb: [SysInfoUSBDevice(name: "Magic Keyboard", vendor: "Apple Inc.", speed: 12_000_000, vendorID: 0x05ac, productID: 0x029c)],
            now: now)
    }

    /// system_profiler -json 的样例：形状和真机的一样
    func profile() -> SysInfoProfile {
        let json = """
        {"SPHardwareDataType":[{"machine_name":"Mac Studio","model_number":"MU963CH/A","boot_rom_version":"11881.61.3",
          "os_loader_version":"11881.61.3","activation_lock_status":"activation_lock_disabled","provisioning_UDID":"00006041-000A11112222801C"}],
         "SPSoftwareDataType":[{"system_integrity":"integrity_enabled"}],
         "SPMemoryDataType":[{"dimm_type":"LPDDR5","dimm_manufacturer":"Hynix"}],
         "SPiBridgeDataType":[{"ibridge_secure_boot":"Full Security","ibridge_sb_ssv":"Enabled"}],
         "SPFirewallDataType":[{"spfirewall_globalstate":"spfirewall_globalstate_allow_all","spfirewall_stealthenabled":"No"}],
         "SPNVMeDataType":[{"_items":[
           {"device_model":"APPLE SSD AP1024Z","size_in_bytes":1000555581440,"device_revision":"1262.60.4","smart_status":"Verified",
            "spnvme_trim_support":"Yes","device_serial":"0ba0test0000001e","detachable_drive":"no"}]},
          {"_items":[{"device_model":"Enclosure SSD 2TB","size_in_bytes":2000398934016,"smart_status":"Failing","detachable_drive":"no"}]}],
         "SPStorageDataType":[
           {"mount_point":"/","physical_drive":{"device_name":"APPLE SSD AP1024Z","medium_type":"ssd","smart_status":"Verified","is_internal_disk":"yes"}},
           {"mount_point":"/Volumes/Work","physical_drive":{"device_name":"Enclosure SSD 2TB","medium_type":"rotational","is_internal_disk":"no"}}],
         "SPDisplaysDataType":[{"sppci_model":"Apple M4 Max","sppci_cores":"40","spdisplays_vendor":"sppci_vendor_Apple",
          "spdisplays_mtlgpufamilysupport":"spdisplays_metal4","spdisplays_ndrvs":[
           {"_spdisplays_displayID":"1","_spdisplays_display-year":"2024","_spdisplays_display-week":"18","_spdisplays_display-serial-number":"TEST0001"}]}],
         "SPBluetoothDataType":[{"controller_properties":{"controller_state":"attrib_on","controller_chipset":"BCM_4388C2",
          "controller_address":"02:00:5E:20:00:01"},
          "device_connected":[{"Test Pods":{"device_minorType":"Headphones","device_batteryLevelLeft":"90%","device_batteryLevelRight":"88%",
            "device_batteryLevelCase":"64%","device_address":"02:00:5E:20:00:03","device_rssi":"-50"}}],
          "device_not_connected":[{"Old Mouse":{"device_minorType":"Mouse","device_address":"02:00:5E:20:00:04"}},
           {"Mystery Thing":{"device_address":"02:00:5E:20:00:05"}}]}],
         "SPThunderboltDataType":[
          {"_name":"thunderboltusb4_bus_1","receptacle_1_tag":{"receptacle_id_key":"2","current_speed_key":"Up to 40 Gb/s"}},
          {"_name":"thunderboltusb4_bus_0","receptacle_1_tag":{"receptacle_id_key":"1","current_speed_key":"40 Gb/s"},
           "_items":[{"_name":"Dock","device_name_key":"Test Dock","vendor_name_key":"Test Vendor","mode_key":"usb_four",
             "receptacle_upstream_ambiguous_tag":{"current_speed_key":"40 Gb/s"},
             "_items":[{"device_name_key":"Chained Drive","mode_key":"thunderbolt_three"}]}]}],
         "SPAudioDataType":[{"_items":[
          {"_name":"Test Speakers","coreaudio_device_output":2,"coreaudio_device_srate":44100,
           "coreaudio_device_transport":"coreaudio_device_type_builtin","coreaudio_default_audio_output_device":"spaudio_yes"},
          {"_name":"Test Mic","coreaudio_device_input":1,"coreaudio_device_srate":48000,
           "coreaudio_device_transport":"coreaudio_device_type_usb","coreaudio_default_audio_input_device":"spaudio_yes"}]}],
         "SPCameraDataType":[{"_name":"Test Camera","spcamera_model-id":"Test Camera"},{"_name":"Virtual Cam","spcamera_model-id":"Cam Extension"}]}
        """
        return SysInfoProfile(json: [Data(json.utf8)], fileVault: true, gatekeeper: false)
    }

    func value(_ report: SysInfoReport, _ key: String) -> String? { item(report, key)?.value }

    func item(_ report: SysInfoReport, _ key: String) -> SysInfoItem? {
        report.sections.flatMap { $0.items + $0.blocks.flatMap(\.items) }.first { $0.key == key }
    }

    // MARK: 报告

    func testQuickReportHasTheInProcessSectionsOnly() {
        let report = SysInfo.report(live: live(), profile: nil)
        XCTAssertFalse(report.complete)
        XCTAssertEqual(report.sections.map(\.kind), [.hardware, .software, .processor, .memory, .graphics, .storage, .network, .security, .usb])
        XCTAssertEqual(report.overview.modelName, "Mac Studio (2025)")
        XCTAssertEqual(report.overview.symbol, "macstudio")
        XCTAssertEqual(report.overview.osVersion, "macOS 26.2")
        XCTAssertEqual(report.overview.storageBytes, 994_662_584_320)
        XCTAssertEqual(value(report, "hardware.cores"), "16 核（12 性能核 + 4 能效核）")
        XCTAssertEqual(value(report, "hardware.memory"), "64 GB")
        XCTAssertEqual(value(report, "software.kernel"), "Darwin 25.2.0 (xnu-12377.61.12~1)")
        XCTAssertEqual(value(report, "software.uptime"), "3 天 4 小时")
        XCTAssertEqual(value(report, "software.user"), "Test User（tester）")
        XCTAssertEqual(value(report, "memory.swap"), "已用 1.07 GB / 2.15 GB")
        // 没有 system_profiler 时显卡用进程内读到的
        XCTAssertEqual(value(report, "graphics.gpu0.name"), "Apple M4 Max")
        XCTAssertEqual(value(report, "graphics.gpu0.cores"), "40 核")
        // 安全那一栏这时只有自动更新和 XProtect
        XCTAssertEqual(report.section(.security)?.items.map(\.key),
                       ["security.update.AutomaticCheckEnabled", "security.update.AutomaticallyInstallMacOSUpdates", "security.xprotect"])
        XCTAssertEqual(item(report, "security.update.AutomaticallyInstallMacOSUpdates")?.tone, .warn)
    }

    func testFullReportMergesProfilerData() {
        let report = SysInfo.report(live: live(), profile: profile())
        XCTAssertTrue(report.complete)
        XCTAssertEqual(report.sections.map(\.kind),
                       [.hardware, .software, .processor, .memory, .graphics, .storage, .network, .security, .bluetooth, .usb,
                        .thunderbolt, .audio, .camera])
        // 硬件：不敏感的在前，序列号这些标识在最后
        XCTAssertEqual(report.section(.hardware)?.items.map(\.key),
                       ["hardware.model", "hardware.identifier", "hardware.chip", "hardware.cores", "hardware.memory",
                        "hardware.modelNumber", "hardware.firmware", "hardware.osLoader", "hardware.serial", "hardware.uuid", "hardware.udid"])
        XCTAssertEqual(value(report, "memory.type"), "LPDDR5")
        XCTAssertEqual(value(report, "graphics.gpu0.metal"), "支持 Metal 4")
        XCTAssertEqual(value(report, "graphics.gpu0.vendor"), "Apple")
        XCTAssertEqual(value(report, "graphics.display0.made"), "2024 年第 18 周")
        XCTAssertEqual(item(report, "graphics.display0.serial")?.sensitive, true)
    }

    /// M5 Pro / Max / Ultra 的两组核心叫 Super + Performance，不是 Performance + Efficiency：按系统给的名字说
    func testCoreGroupsUseTheNamesTheSystemGives() {
        var m = machine(groups: [.init("Super", 10), .init("Performance", 20)])
        m.physicalCores = 30
        XCTAssertEqual(SysInfo.coreSummary(m), "30 核（10 超级核 + 20 性能核）")
        let processor = SysInfo.processor(m)
        XCTAssertEqual(processor.items.first { $0.key == "processor.group0" }.map { "\($0.label)=\($0.value)" }, "超级核=10")
        XCTAssertEqual(processor.items.first { $0.key == "processor.group1" }.map { "\($0.label)=\($0.value)" }, "性能核=20")
        XCTAssertEqual(processor.items.first { $0.key == "processor.cache0.l1" }?.label, "超级核 L1 缓存")
        XCTAssertEqual(processor.items.first { $0.key == "processor.cache1.l2" }.map { "\($0.label)=\($0.value)" }, "性能核 L2 缓存=4 MB")
        // 不认得的名字原样显示
        XCTAssertEqual(SysInfoMachine.coreGroupTitle("Turbo"), "Turbo")
        // Intel：不分组
        var intel = machine(groups: [])
        intel.architecture = "x86_64"
        intel.physicalCores = 8
        intel.logicalCores = 16
        intel.caches = [.init(l1i: 32 << 10, l1d: 32 << 10, l2: 256 << 10, l3: 16 << 20)]
        intel.frequencyHz = 2_300_000_000
        XCTAssertEqual(SysInfo.coreSummary(intel), "8 核")
        let p = SysInfo.processor(intel)
        XCTAssertEqual(p.items.map(\.key), ["processor.name", "processor.architecture", "processor.physical", "processor.logical",
                                           "processor.frequency", "processor.cache0.l1", "processor.cache0.l2", "processor.cache0.l3"])
        XCTAssertEqual(p.items.first { $0.key == "processor.cache0.l3" }.map { "\($0.label)=\($0.value)" }, "L3 缓存=16 MB")
        XCTAssertEqual(p.items.first { $0.key == "processor.frequency" }?.value, "2.30 GHz")
    }

    // MARK: 显示器

    func testDisplayBlock() {
        let d = SysInfoDisplay(id: 7, name: "Test Display", isMain: true, pixelWidth: 3840, pixelHeight: 2160, pointWidth: 1920, pointHeight: 1080,
                               refreshRate: 239.76, rotation: 0, widthMM: 590, heightMM: 330, colorProfile: "Test Profile")
        let block = SysInfo.display(d, index: 0)
        XCTAssertEqual(block.title, "Test Display")
        XCTAssertEqual(block.badge, "主显示器")
        let values = Dictionary(uniqueKeysWithValues: block.items.map { ($0.key, $0.value) })
        XCTAssertEqual(values["graphics.display0.resolution"], "3840 × 2160")
        XCTAssertEqual(values["graphics.display0.looksLike"], "1920 × 1080（HiDPI 2x）")
        XCTAssertEqual(values["graphics.display0.refresh"], "239.76 Hz")
        XCTAssertEqual(values["graphics.display0.size"], "约 26.6 英寸（166 ppi）")
        XCTAssertNil(values["graphics.display0.rotation"])
        // 没开 HiDPI、报不出物理尺寸、竖着放的
        let plain = SysInfo.display(SysInfoDisplay(id: 8, name: "Projector", pixelWidth: 1920, pixelHeight: 1080, pointWidth: 1920,
                                                   pointHeight: 1080, refreshRate: 60, rotation: 90), index: 1)
        XCTAssertNil(plain.badge)
        XCTAssertEqual(plain.items.map(\.key), ["graphics.display1.type", "graphics.display1.resolution", "graphics.display1.refresh",
                                               "graphics.display1.rotation"])
        XCTAssertEqual(SysInfoText.hertz(60), "60 Hz")
        XCTAssertEqual(SysInfoText.hertz(59.94), "59.94 Hz")
        XCTAssertNil(SysInfoText.diagonalInches(widthMM: 0, heightMM: 0))
        XCTAssertEqual(SysInfoText.diagonalInches(widthMM: 597, heightMM: 336).map { ($0 * 10).rounded() / 10 }, 27.0)
    }

    // MARK: 存储

    func testStorageBlocksAndDriveBadges() {
        let volumes = [
            VolumeInfo(name: "Macintosh HD", mountPath: "/", total: 994_662_584_320, free: 412_300_000_000, kind: .startup, fileSystem: "apfs"),
            VolumeInfo(name: "Work", mountPath: "/Volumes/Work", total: 2_000_398_934_016, free: 12_000_000_000, kind: .external,
                       fileSystem: "apfs", connection: "USB", isReadOnly: true, isEjectable: true),
        ]
        let section = SysInfo.storage(volumes, profile())
        XCTAssertEqual(section.blocks.map(\.title), ["APPLE SSD AP1024Z", "Enclosure SSD 2TB", "Macintosh HD", "Work"])
        // 硬盘盒里的盘 system_profiler 也写着“不可拆卸”：内置还是外置按它上面的卷所在的硬盘判断
        XCTAssertEqual(section.blocks.map(\.badge), ["内置硬盘", "外置硬盘", "启动盘", "外置"])
        let values = Dictionary(uniqueKeysWithValues: section.blocks.flatMap(\.items).map { ($0.key, $0) })
        XCTAssertEqual(values["storage.nvme0.smart"]?.value, "正常")
        XCTAssertEqual(values["storage.nvme0.smart"]?.tone, .good)
        XCTAssertEqual(values["storage.nvme1.smart"]?.tone, .warn)
        XCTAssertEqual(values["storage.nvme0.trim"]?.value, "支持")
        XCTAssertEqual(values["storage.nvme0.serial"]?.sensitive, true)
        XCTAssertEqual(values["storage.volume0.free"]?.value, "412 GB（41%）")
        XCTAssertEqual(values["storage.volume0.drive"]?.value, "APPLE SSD AP1024Z")
        XCTAssertEqual(values["storage.volume1.medium"]?.value, "机械硬盘")
        XCTAssertEqual(values["storage.volume1.readOnly"]?.value, "是")
        // 快满了的卷标出来（和磁盘页一个标准：剩余不到 10%，大盘最多按 20 GB 算）
        XCTAssertNil(values["storage.volume0.free"]?.tone)
        XCTAssertEqual(values["storage.volume1.free"]?.tone, .warn)
        // 没有 system_profiler 时只有卷
        XCTAssertEqual(SysInfo.storage(volumes, nil).blocks.map(\.title), ["Macintosh HD", "Work"])
    }

    // MARK: 网络

    func testNetworkBlocksPutConnectedFirstAndFoldIdlePorts() {
        let section = SysInfo.network(live().network, system())
        XCTAssertEqual(section.items.map(\.key), ["network.hostName", "network.primary", "network.router", "network.dns"])
        XCTAssertEqual(section.items[1].value, "Ethernet（en0）")
        XCTAssertEqual(section.items[3].value, "192.168.1.1, 1.1.1.1")
        // 当前上网的那个排第一，其他连着的在后，Wi-Fi 开着但没连上也单独一块；没连着的硬件端口挤在最后一块里
        XCTAssertEqual(section.blocks.map(\.title), ["Ethernet", "VPN", "Wi-Fi", "没连着的端口"])
        XCTAssertEqual(section.blocks.map(\.badge), ["已连接", "已连接", "未连接", "MAC 地址"])
        let ethernet = Dictionary(uniqueKeysWithValues: section.blocks[0].items.map { ($0.key, $0) })
        XCTAssertEqual(ethernet["network.en0.speed"]?.value, "10 Gb/s")
        XCTAssertEqual(ethernet["network.en0.ipv4.0"]?.sensitive, true)
        XCTAssertEqual(ethernet["network.en0.netmask"]?.sensitive, false)
        XCTAssertEqual(ethernet["network.en0.mac"]?.sensitive, true)
        let idle = section.blocks[3].items
        XCTAssertEqual(idle.map(\.label), ["Thunderbolt 1（en5）"])
        XCTAssertEqual(idle.map(\.sensitive), [true])
    }

    func testWiFiRows() {
        let wifi = SysInfoWiFi(interface: "en1", powerOn: true, ssid: "TestNet", phyMode: 6, channel: 149, band: 2, width: 3, security: 11,
                               rssi: -52, noise: -92, transmitRate: 1200.5, countryCode: "CN")
        let i = SysInfoInterface(bsdName: "en1", displayName: "Wi-Fi", type: "IEEE80211", mac: "02:00:5e:10:00:02", ipv4: ["192.168.1.24"],
                                 netmask: "255.255.255.0", isUp: true, mtu: 1500, linkSpeed: 1_000_000)
        let values = Dictionary(uniqueKeysWithValues: SysInfo.interface(i, wifi: wifi).items.map { ($0.key, $0) })
        XCTAssertEqual(values["network.en1.wifi.ssid"]?.sensitive, true)
        XCTAssertEqual(values["network.en1.wifi.mode"]?.value, "802.11ax (Wi-Fi 6)")
        XCTAssertEqual(values["network.en1.wifi.channel"]?.value, "149（5 GHz，80 MHz）")
        XCTAssertEqual(values["network.en1.wifi.security"]?.value, "WPA3 个人级")
        XCTAssertEqual(values["network.en1.wifi.signal"]?.value, "-52 dBm / -92 dBm")
        XCTAssertEqual(values["network.en1.wifi.rate"]?.value, "1.2 Gb/s")
        // Wi-Fi 的“速率”看发送速率，不看接口上那个名义值
        XCTAssertNil(values["network.en1.speed"])
        // 关着的 Wi-Fi 只说一句
        let off = SysInfo.interface(SysInfoInterface(bsdName: "en1", displayName: "Wi-Fi", type: "IEEE80211"),
                                    wifi: SysInfoWiFi(interface: "en1", powerOn: false))
        XCTAssertEqual(off.items.map(\.key), ["network.en1.device", "network.en1.wifi.power"])
        XCTAssertEqual(off.badge, "未连接")
        XCTAssertEqual(SysInfo.interfaceTitle("utun3"), "VPN")
        XCTAssertEqual(SysInfo.interfaceTitle("bridge100"), "虚拟网桥")
        XCTAssertEqual(SysInfoText.bitRate(480_000_000), "480 Mb/s")
        XCTAssertEqual(SysInfoText.bitRate(2_500_000_000), "2.5 Gb/s")
    }

    // MARK: 电池

    func testBatteryRows() {
        // Apple 芯片的笔记本：MaxCapacity / CurrentCapacity 是百分比，毫安时在 AppleRaw… 里
        let raw: [String: Any] = [
            "BatteryInstalled": true, "CycleCount": 212, "DesignCapacity": 6249, "AppleRawMaxCapacity": 5561, "AppleRawCurrentCapacity": 4170,
            "MaxCapacity": 100, "CurrentCapacity": 75, "Temperature": 3012, "Voltage": 12_480, "IsCharging": false, "ExternalConnected": true,
            "FullyCharged": false, "DesignCycleCount9C": 1000, "Serial": "TESTBATTERY0001",
            "AdapterDetails": ["Watts": 96, "Name": "96W USB-C Power Adapter"],
        ]
        let values = SysInfoLive.batteryValues(from: raw)
        XCTAssertNotNil(values)
        let section = SysInfo.power(values ?? [:], lowPowerMode: false)
        let rows = Dictionary(uniqueKeysWithValues: section.items.map { ($0.key, $0) })
        XCTAssertEqual(rows["power.level"]?.value, "75%")
        XCTAssertEqual(rows["power.state"]?.value, "接着电源，没在充电")
        XCTAssertEqual(rows["power.cycles"]?.value, "212（设计寿命 1000 次）")
        XCTAssertEqual(rows["power.health"]?.value, "89%")
        XCTAssertEqual(rows["power.health"]?.tone, .good)
        XCTAssertEqual(rows["power.capacity"]?.value, "5561 mAh / 6249 mAh")
        XCTAssertEqual(rows["power.temperature"]?.value, "30.1 °C")
        XCTAssertEqual(rows["power.voltage"]?.value, "12.48 V")
        XCTAssertEqual(rows["power.adapter"]?.value, "96W USB-C Power Adapter · 96 W")
        XCTAssertEqual(rows["power.serial"]?.sensitive, true)
        // 老化了的电池标出来；用电池时不说适配器
        var worn = raw
        worn["AppleRawMaxCapacity"] = 4500
        worn["ExternalConnected"] = false
        let wornRows = Dictionary(uniqueKeysWithValues: SysInfo.power(SysInfoLive.batteryValues(from: worn) ?? [:], lowPowerMode: true)
            .items.map { ($0.key, $0) })
        XCTAssertEqual(wornRows["power.health"]?.value, "72%")
        XCTAssertEqual(wornRows["power.health"]?.tone, .warn)
        XCTAssertEqual(wornRows["power.state"]?.value, "用电池供电")
        XCTAssertNil(wornRows["power.adapter"])
        XCTAssertEqual(wornRows["power.lowPower"]?.value, "已打开")
        // Intel 的笔记本：MaxCapacity / CurrentCapacity 直接是毫安时
        let intel: [String: Any] = ["CycleCount": 300, "DesignCapacity": 8790, "MaxCapacity": 7910, "CurrentCapacity": 3955, "IsCharging": true]
        let intelRows = Dictionary(uniqueKeysWithValues: SysInfo.power(SysInfoLive.batteryValues(from: intel) ?? [:], lowPowerMode: false)
            .items.map { ($0.key, $0) })
        XCTAssertEqual(intelRows["power.level"]?.value, "50%")
        XCTAssertEqual(intelRows["power.health"]?.value, "90%")
        XCTAssertEqual(intelRows["power.state"]?.value, "正在充电")
        // 没装电池的（台式机上这个服务偶尔也在）
        XCTAssertNil(SysInfoLive.batteryValues(from: ["BatteryInstalled": false, "CycleCount": 0]))
        // 有电池时多一个分类，图标是笔记本
        var l = live()
        l.battery = values
        l.machine.hasBattery = true
        l.machine.productName = nil
        l.machine.modelIdentifier = "Mac16,1"
        let report = SysInfo.report(live: l, profile: nil)
        XCTAssertTrue(report.sections.contains { $0.kind == .power })
        XCTAssertEqual(report.overview.symbol, "laptopcomputer")
        // 设备树里没有名字（Intel）时用 system_profiler 的，再没有就用型号标识符
        XCTAssertEqual(report.overview.modelName, "Mac16,1")
        XCTAssertEqual(SysInfo.report(live: l, profile: profile()).overview.modelName, "Mac Studio")
    }

    // MARK: USB

    func testUSBDevices() {
        // 主机自己的根集线器不算设备
        XCTAssertNil(SysInfoLive.usbDevice(from: ["USB Product Name": "USB3.1 Root Hub", "bDeviceClass": 9, "locationID": 0x0200_0000]))
        XCTAssertNil(SysInfoLive.usbDevice(from: ["__name": "AppleUSBXHCI Root Hub Simulation", "bDeviceClass": 9, "locationID": 0x0300_0000]))
        let hub = SysInfoLive.usbDevice(from: ["USB Product Name": "USB3 HUB", "USB Vendor Name": "Test Corp", "bDeviceClass": 9,
                                               "locationID": 0x0210_0000, "idVendor": 0x8087, "idProduct": 0x5787, "Device Speed": 4])
        XCTAssertEqual(hub?.isHub, true)
        XCTAssertEqual(hub?.speed, 10_000_000_000)
        // 新系统直接给 bit/s；名字只有注册表里的那个时也用得上
        let dongle = SysInfoLive.usbDevice(from: ["__name": "Test Dongle", "UsbLinkSpeed": 12_000_000, "idVendor": 0x1532, "idProduct": 0x7b])
        XCTAssertEqual(dongle?.name, "Test Dongle")
        XCTAssertEqual(dongle?.speed, 12_000_000)
        let section = SysInfo.usb([hub, dongle].compactMap { $0 } + [SysInfoUSBDevice(name: "Apple Keyboard", vendor: "Apple")])
        XCTAssertEqual(section.items.map(\.value), ["Test Corp · 集线器 · 10 Gb/s · 8087:5787", "12 Mb/s · 1532:007b", "已连接"])
        XCTAssertTrue(SysInfo.usb([]).isEmpty)
    }

    // MARK: system_profiler

    func testBluetoothSection() throws {
        let section = try XCTUnwrap(profile().bluetooth())
        XCTAssertEqual(section.items.map(\.key), ["bluetooth.state", "bluetooth.chipset", "bluetooth.address"])
        XCTAssertEqual(section.items[0].value, "已打开")
        XCTAssertEqual(section.items[2].sensitive, true)
        XCTAssertEqual(section.blocks.map(\.title), ["Test Pods", "配对过，现在没连着"])
        let pods = Dictionary(uniqueKeysWithValues: section.blocks[0].items.map { ($0.key, $0) })
        XCTAssertEqual(pods["bluetooth.device0.type"]?.value, "耳机")
        XCTAssertEqual(pods["bluetooth.device0.battery"]?.value, "左 90% · 右 88% · 充电盒 64%")
        XCTAssertEqual(pods["bluetooth.device0.rssi"]?.value, "-50 dBm")
        XCTAssertEqual(pods["bluetooth.device0.address"]?.sensitive, true)
        // 没连着的一行一个：名字 + 类型（不知道类型的写“未连接”）；地址不列
        XCTAssertEqual(section.blocks[1].items.map { "\($0.label)=\($0.value)" }, ["Old Mouse=鼠标", "Mystery Thing=未连接"])
        XCTAssertFalse(section.blocks[1].items.contains(where: \.sensitive))
        XCTAssertNil(SysInfoProfile().bluetooth())
    }

    func testThunderboltSectionSortsPortsAndFlattensChains() throws {
        let section = try XCTUnwrap(profile().thunderbolt())
        XCTAssertEqual(section.blocks.map(\.title), ["1 号端口", "2 号端口"])
        XCTAssertEqual(section.blocks.map(\.badge), ["已连接", "没接设备"])
        XCTAssertEqual(section.blocks[0].items.map { "\($0.label)=\($0.value)" },
                       ["速率=40 Gb/s", "Test Dock=Test Vendor · USB4 · 40 Gb/s", "Chained Drive=雷雳 3"])
        XCTAssertEqual(section.blocks[1].items.map(\.value), ["最高 40 Gb/s"])
        XCTAssertEqual(SysInfoProfile.thunderboltMode("usb_four_v2"), "USB4 v2")
        XCTAssertEqual(SysInfoProfile.thunderboltMode("something_new"), "something new")
    }

    func testAudioAndCameraSections() throws {
        let audio = try XCTUnwrap(profile().audio())
        XCTAssertEqual(audio.items.map { "\($0.label)=\($0.value)" },
                       ["Test Speakers=输出 2 声道 · 44.1 kHz · 内建 · 默认输出", "Test Mic=输入 1 声道 · 48 kHz · USB · 默认输入"])
        XCTAssertEqual(SysInfoProfile.audioTransport("coreaudio_device_type_displayport"), "DisplayPort")
        XCTAssertEqual(SysInfoProfile.audioTransport("coreaudio_device_type_somethingnew"), "somethingnew")
        let camera = try XCTUnwrap(profile().camera())
        // 型号和名字一样时不重复写
        XCTAssertEqual(camera.items.map { "\($0.label)=\($0.value)" }, ["Test Camera=已连接", "Virtual Cam=Cam Extension"])
    }

    func testSecurityRows() {
        let rows = Dictionary(uniqueKeysWithValues: profile().securityItems().map { ($0.key, $0) })
        XCTAssertEqual(rows["security.sip"]?.value, "已启用")
        XCTAssertEqual(rows["security.sip"]?.tone, .good)
        XCTAssertEqual(rows["security.secureBoot"]?.value, "完整安全性")
        XCTAssertEqual(rows["security.ssv"]?.tone, .good)
        XCTAssertEqual(rows["security.fileVault"]?.value, "已打开")
        XCTAssertEqual(rows["security.gatekeeper"]?.value, "已关闭")
        XCTAssertEqual(rows["security.gatekeeper"]?.tone, .warn)
        // 防火墙关着是系统的默认状态：不标成“要留意”，也不提隐身模式
        XCTAssertEqual(rows["security.firewall"]?.value, "已关闭")
        XCTAssertNil(rows["security.firewall"]?.tone)
        XCTAssertNil(rows["security.stealth"])
        XCTAssertEqual(rows["security.activationLock"]?.value, "已关闭")
        // 不认得的代号原样显示，不吞掉
        let odd = SysInfoProfile(json: [Data(#"{"SPSoftwareDataType":[{"system_integrity":"integrity_custom"}],"SPiBridgeDataType":[{"ibridge_secure_boot":"Custom Mode"}],"SPFirewallDataType":[{"spfirewall_globalstate":"spfirewall_globalstate_block_all","spfirewall_stealthenabled":"Yes"}]}"#.utf8)])
        let oddRows = Dictionary(uniqueKeysWithValues: odd.securityItems().map { ($0.key, $0) })
        XCTAssertEqual(oddRows["security.sip"]?.value, "integrity_custom")
        XCTAssertEqual(oddRows["security.secureBoot"]?.value, "Custom Mode")
        XCTAssertEqual(oddRows["security.firewall"]?.value, "已打开（阻止所有传入连接）")
        XCTAssertEqual(oddRows["security.stealth"]?.value, "已打开")
        // 读不到文件保险箱 / 门禁的状态时不出现这两行
        XCTAssertNil(oddRows["security.fileVault"])
        XCTAssertNil(oddRows["security.gatekeeper"])
        XCTAssertEqual(SysInfoProfile.fileVaultState("FileVault is On.\n"), true)
        XCTAssertEqual(SysInfoProfile.fileVaultState("FileVault is Off.\n"), false)
        XCTAssertNil(SysInfoProfile.fileVaultState(""))
        XCTAssertEqual(SysInfoProfile.gatekeeperState("assessments enabled\n"), true)
        XCTAssertEqual(SysInfoProfile.gatekeeperState("assessments disabled\n"), false)
    }

    func testProfilerValueHelpers() {
        XCTAssertEqual(SysInfoProfile.flag("spdisplays_yes"), true)
        XCTAssertEqual(SysInfoProfile.flag("spaudio_no"), false)
        XCTAssertEqual(SysInfoProfile.flag("attrib_on"), true)
        XCTAssertEqual(SysInfoProfile.flag("Enabled"), true)
        XCTAssertEqual(SysInfoProfile.flag("FALSE"), false)
        XCTAssertNil(SysInfoProfile.flag("maybe"))
        XCTAssertEqual(SysInfoProfile.text(NSNumber(value: 48000)), "48000")
        XCTAssertNil(SysInfoProfile.text("   "))
        XCTAssertEqual(SysInfoProfile.metal("spdisplays_metal3"), "支持 Metal 3")
        XCTAssertEqual(SysInfoProfile.metal("spdisplays_somethingelse"), "somethingelse")
        XCTAssertEqual(SysInfoProfile.sampleRate(44100), "44.1 kHz")
        XCTAssertEqual(SysInfoProfile.speed("Up to 120 Gb/s"), "最高 120 Gb/s")
        // 坏的 JSON、空的输出：什么都没有，但不崩
        let broken = SysInfoProfile(json: [Data("not json".utf8), Data()])
        XCTAssertTrue(broken.hardwareItems().isEmpty)
        XCTAssertTrue(broken.securityItems().isEmpty)
        XCTAssertNil(broken.audio())
        // Intel 的内存：每条一块
        let intel = SysInfoProfile(json: [Data(#"{"SPMemoryDataType":[{"is_memory_upgradeable":"Yes","_items":[{"_name":"BANK 0/DIMM0","dimm_size":"16 GB","dimm_type":"DDR4","dimm_speed":"2667 MHz"}]}]}"#.utf8)])
        let memory = intel.memory()
        XCTAssertEqual(memory.items.map { "\($0.label)=\($0.value)" }, ["可升级=是"])
        XCTAssertEqual(memory.blocks.map(\.title), ["BANK 0/DIMM0"])
        XCTAssertEqual(memory.blocks.first?.items.map(\.value), ["16 GB", "DDR4", "2667 MHz"])
    }

    // MARK: 打码、搜索、导出

    func testSensitiveValuesAreMaskedUntilRevealed() {
        let report = SysInfo.report(live: live(), profile: profile())
        let sensitive = report.sections.flatMap { $0.items + $0.blocks.flatMap(\.items) }.filter(\.sensitive).map(\.key)
        // 能认出这台电脑、这个人、所在网络的都在里面
        for key in ["hardware.serial", "hardware.uuid", "hardware.udid", "software.computerName", "software.user", "network.hostName",
                    "network.router", "network.dns", "network.en0.ipv4.0", "network.en0.ipv6.0", "network.en0.mac", "network.en5.mac",
                    "storage.nvme0.serial", "graphics.display0.serial", "bluetooth.address", "bluetooth.device0.address"] {
            XCTAssertTrue(sensitive.contains(key), key)
        }
        // 不是标识的不打码
        for key in ["hardware.model", "hardware.chip", "software.version", "network.en0.netmask", "storage.volume0.capacity"] {
            XCTAssertFalse(sensitive.contains(key), key)
        }
        let serial = item(report, "hardware.serial")
        XCTAssertEqual(serial?.display(reveal: false), SysInfoItem.mask)
        XCTAssertEqual(serial?.display(reveal: true), "F0RTEST123")
        // 打码的文本里一个标识都没有；显示出来时才有
        let masked = report.text(reveal: false)
        for secret in ["F0RTEST123", "00000000-1111-2222-3333-444455556666", "Test Mac", "tester", "192.168.1.23", "02:00:5e:10:00:01",
                       "02:00:5E:20:00:03", "0ba0test0000001e", "TEST0001", "test-mac.local", "00006041-000A11112222801C"] {
            XCTAssertFalse(masked.contains(secret), secret)
            XCTAssertTrue(report.text(reveal: true).contains(secret), secret)
        }
        XCTAssertTrue(masked.hasPrefix("Mac Studio (2025) · Apple M4 Max · 64 GB · macOS 26.2 (25C56)"))
        XCTAssertTrue(masked.contains("== 硬件\n型号名称: Mac Studio (2025)"))
        XCTAssertTrue(masked.contains("-- Studio Display（主显示器）\n   类型: 外接显示器"))
        // 只导出几类
        let only = report.text(reveal: false, sections: report.sections.filter { $0.kind == .memory })
        XCTAssertTrue(only.contains("== 内存"))
        XCTAssertFalse(only.contains("== 硬件"))
    }

    func testSearch() {
        let report = SysInfo.report(live: live(), profile: profile())
        // 行的名称、值
        XCTAssertEqual(report.filtered("lpddr", reveal: false).map(\.kind), [.memory])
        XCTAssertEqual(report.filtered("lpddr", reveal: false).first?.items.map(\.key), ["memory.type"])
        // 分类名：整类留下
        XCTAssertEqual(report.filtered("蓝牙", reveal: false).first?.rowCount, report.section(.bluetooth)?.rowCount)
        // 小块的标题：这一块整块留下
        let pods = report.filtered("test pods", reveal: false)
        XCTAssertEqual(pods.map(\.kind), [.bluetooth])
        XCTAssertEqual(pods.first?.blocks.map(\.title), ["Test Pods"])
        XCTAssertEqual(pods.first?.items.count, 0)
        // 打着码的值搜不到；显示出来以后可以
        XCTAssertTrue(report.filtered("F0RTEST", reveal: false).isEmpty)
        XCTAssertEqual(report.filtered("F0RTEST", reveal: true).first?.items.map(\.key), ["hardware.serial"])
        // 单独点开的那一行也可以
        XCTAssertEqual(report.filtered("F0RTEST") { $0.key == "hardware.serial" }.first?.items.map(\.key), ["hardware.serial"])
        // 标识那一行的名称照样搜得到
        XCTAssertTrue(report.filtered("序列号", reveal: false).contains { $0.kind == .hardware })
        // 空的搜索词：全部
        XCTAssertEqual(report.filtered("  ", reveal: false).count, report.sections.count)
        XCTAssertTrue(report.filtered("zzzz-no-such-thing", reveal: true).isEmpty)
    }

    func testKeysAreUniqueAndReportIsCodable() throws {
        let report = SysInfo.report(live: live(), profile: profile())
        let keys = report.sections.flatMap { $0.items + $0.blocks.flatMap(\.items) }.map(\.key)
        XCTAssertEqual(Set(keys).count, keys.count, "行的 key 不能重复：界面按它认行、记哪一行点开了")
        let blocks = report.sections.flatMap(\.blocks).map(\.id)
        XCTAssertEqual(Set(blocks).count, blocks.count)
        let data = try JSONEncoder().encode(report)
        XCTAssertEqual(try JSONDecoder().decode(SysInfoReport.self, from: data), report)
    }

    // MARK: 名字里的人名

    func testOwnerNamesInDeviceNamesAreMasked() {
        XCTAssertEqual(SysInfoPrivacy.ownerMasked("小明的 AirPods Pro"), "••••的 AirPods Pro")
        XCTAssertEqual(SysInfoPrivacy.ownerMasked("Sam’s iPhone Camera"), "••••’s iPhone Camera")
        XCTAssertEqual(SysInfoPrivacy.ownerMasked("Sam's Magic Mouse"), "••••'s Magic Mouse")
        XCTAssertEqual(SysInfoPrivacy.ownerMasked("AirPods Pro de Jean"), "AirPods Pro de ••••")
        XCTAssertNil(SysInfoPrivacy.ownerMasked("Studio Display"))
        XCTAssertNil(SysInfoPrivacy.ownerMasked("Macintosh HD"))
        // “'s” 后面接着字母的不是所有格
        XCTAssertNil(SysInfoPrivacy.ownerMasked("Test'solid Drive"))
        XCTAssertEqual(SysInfoPrivacy.owner(of: "小明的 Mac Studio"), "小明")
        // 用户的名字：全名、各段、账户名、电脑名里的主人；常见词和太短的不算
        let tokens = SysInfoPrivacy.tokens(fullName: "Sam Example", userName: "admin", computerName: "小明的 Mac Studio")
        XCTAssertEqual(tokens, ["Sam Example", "Example", "Sam", "小明"])
        XCTAssertEqual(SysInfoPrivacy.tokens(fullName: "Li", userName: "li", computerName: "Mac Studio"), [])
        XCTAssertEqual(SysInfoPrivacy.replacingTokens(in: "sam-backup (EXAMPLE)", tokens: tokens), "••••-backup (••••)")
    }

    func testReportMasksOwnerNamesUntilRevealed() throws {
        var l = live()
        l.volumes.append(VolumeInfo(name: "Tester Backup", mountPath: "/Volumes/Tester Backup", total: 500_000_000_000, free: 250_000_000_000,
                                    kind: .external, fileSystem: "apfs"))
        l.volumes.append(VolumeInfo(name: "小明的硬盘", mountPath: "/Volumes/小明的硬盘", total: 500_000_000_000, free: 250_000_000_000,
                                    kind: .external, fileSystem: "apfs"))
        l.usb.append(SysInfoUSBDevice(name: "Test User’s iPhone", vendor: "Apple Inc."))
        let json = #"{"SPBluetoothDataType":[{"device_connected":[{"小明的 AirPods":{"device_minorType":"Headphones"}}],"device_not_connected":[{"Tester Mouse":{"device_minorType":"Mouse"}}]}],"SPAudioDataType":[{"_items":[{"_name":"小明的 AirPods","coreaudio_device_output":2}]}],"SPCameraDataType":[{"_name":"Test User’s iPhone Camera"}]}"#
        let report = SysInfo.report(live: l, profile: SysInfoProfile(json: [Data(json.utf8)]))
        // 所有格：不管是不是这个用户的名字都打码；用户自己的名字（全名 Test User、账户名 tester）出现在哪儿换哪儿
        let bluetooth = try XCTUnwrap(report.section(.bluetooth))
        XCTAssertEqual(bluetooth.blocks[0].title, "小明的 AirPods")
        XCTAssertEqual(bluetooth.blocks[0].displayTitle(reveal: false), "••••的 AirPods")
        XCTAssertEqual(bluetooth.blocks[0].displayTitle(reveal: true), "小明的 AirPods")
        XCTAssertEqual(bluetooth.blocks[1].items[0].displayLabel(reveal: false), "•••• Mouse")
        XCTAssertEqual(report.section(.audio)?.items[0].displayLabel(reveal: false), "••••的 AirPods")
        XCTAssertEqual(report.section(.camera)?.items[0].displayLabel(reveal: false), "••••’s iPhone Camera")
        XCTAssertEqual(report.section(.usb)?.items.last?.displayLabel(reveal: false), "••••’s iPhone")
        let storage = try XCTUnwrap(report.section(.storage))
        XCTAssertEqual(storage.blocks.map { $0.displayTitle(reveal: false) }, ["Macintosh HD", "•••• Backup", "••••的硬盘"])
        XCTAssertEqual(item(report, "storage.volume1.mount")?.display(reveal: false), "/Volumes/•••• Backup")
        XCTAssertEqual(item(report, "storage.volume2.mount")?.display(reveal: false), "/Volumes/••••的硬盘")
        XCTAssertEqual(item(report, "storage.volume2.mount")?.display(reveal: true), "/Volumes/小明的硬盘")
        XCTAssertEqual(item(report, "storage.volume2.mount")?.hasMask, true)
        // 没有人名的照常显示
        XCTAssertNil(item(report, "storage.volume0.mount")?.maskedValue)
        XCTAssertEqual(item(report, "hardware.model")?.hasMask, false)
        // 导出的文字、搜索都按看得见的来
        let masked = report.text(reveal: false)
        for secret in ["小明", "Tester", "Test User"] { XCTAssertFalse(masked.contains(secret), secret) }
        XCTAssertTrue(report.text(reveal: true).contains("小明的 AirPods"))
        XCTAssertTrue(report.filtered("小明", reveal: false).isEmpty)
        XCTAssertEqual(Set(report.filtered("小明", reveal: true).map(\.kind)), [.storage, .bluetooth, .audio])
        XCTAssertTrue(SysInfoReport.hasMask(report.sections))
        // 页面上单独点开的那一行：导出时这一行是原样的，别的还是打着码的
        let one = report.text(titlesRevealed: false) { $0.key == "storage.volume2.mount" }
        XCTAssertTrue(one.contains("/Volumes/小明的硬盘"))
        XCTAssertFalse(one.contains("F0RTEST123"))
    }

    // MARK: 文字

    func testText() {
        XCTAssertEqual(SysInfoText.duration(59), "0 分钟")
        XCTAssertEqual(SysInfoText.duration(8 * 60), "8 分钟")
        XCTAssertEqual(SysInfoText.duration(5 * 3600 + 12 * 60), "5 小时 12 分钟")
        XCTAssertEqual(SysInfoText.duration(8 * 86400 + 23 * 3600 + 59 * 60), "8 天 23 小时")
        XCTAssertEqual(SysInfoText.duration(-5), "0 分钟")
        XCTAssertEqual(ByteFormat.memory(96 << 30), "96 GB")
        XCTAssertEqual(ByteFormat.memory(Int64(1.5 * 1_073_741_824)), "1.5 GB")
        XCTAssertEqual(ByteFormat.memory(512 << 20), "512 MB")
        XCTAssertEqual(ByteFormat.binary(192 << 10), "192 KB")
        XCTAssertEqual(ByteFormat.binary(16 << 20), "16 MB")
        XCTAssertEqual(ByteFormat.binary(16384), "16 KB")
        XCTAssertEqual(ByteFormat.binary(1536), "1.5 KB")
        XCTAssertEqual(SysInfoText.deviceSymbol(modelName: "MacBook Pro (14-inch, 2024)", modelIdentifier: "Mac16,1", hasBattery: true), "laptopcomputer")
        XCTAssertEqual(SysInfoText.deviceSymbol(modelName: "Mac mini (2024)", modelIdentifier: "Mac16,10", hasBattery: false), "macmini")
        XCTAssertEqual(SysInfoText.deviceSymbol(modelName: "iMac", modelIdentifier: "iMac21,1", hasBattery: false), "desktopcomputer")
        XCTAssertEqual(SysInfoLive.xnuVersion("Darwin Kernel Version 25.2.0: Tue Nov 18 21:09:55 PST 2025; root:xnu-12377.61.12~1/RELEASE_ARM64_T6041"),
                       "xnu-12377.61.12~1")
        XCTAssertNil(SysInfoLive.xnuVersion("Darwin Kernel"))
        XCTAssertEqual(SysInfoLive.timeZoneText(TimeZone(identifier: "Asia/Shanghai")!, at: now), "Asia/Shanghai (GMT+8)")
        XCTAssertEqual(SysInfoLive.timeZoneText(TimeZone(identifier: "Asia/Kolkata")!, at: now), "Asia/Kolkata (GMT+5:30)")
        XCTAssertEqual(SysInfoLive.timeZoneText(TimeZone(identifier: "America/Bogota")!, at: now), "America/Bogota (GMT-5)")
    }

    // MARK: 真机

    /// 在跑测试的这台机器上真读一遍：不崩，该有的都有。只看形状，不看具体的值
    func testReadingThisMachineGivesAPlausibleReport() {
        let live = SysInfoLive.read()
        XCTAssertFalse(live.machine.modelIdentifier.isEmpty)
        XCTAssertGreaterThan(live.machine.memoryBytes, 1 << 30)
        XCTAssertGreaterThan(live.machine.physicalCores, 0)
        XCTAssertFalse(live.system.osVersion.isEmpty)
        XCTAssertFalse(live.system.osBuild.isEmpty)
        XCTAssertNotNil(live.system.bootTime)
        XCTAssertTrue(live.volumes.contains { $0.kind == .startup })
        // 分了组的话，各组加起来就是全部核心
        if !live.machine.coreGroups.isEmpty {
            XCTAssertEqual(live.machine.coreGroups.reduce(0) { $0 + $1.count }, live.machine.physicalCores)
            XCTAssertEqual(live.machine.caches.count, live.machine.coreGroups.count)
        }
        let report = SysInfo.report(live: live, profile: nil)
        for kind in [SysInfoSection.Kind.hardware, .software, .processor, .memory, .storage] {
            XCTAssertNotNil(report.section(kind), kind.rawValue)
        }
        let keys = report.sections.flatMap { $0.items + $0.blocks.flatMap(\.items) }.map(\.key)
        XCTAssertEqual(Set(keys).count, keys.count)
        XCTAssertFalse(report.complete)
    }
}
