import Foundation

// 把读到的东西排成“本机信息”页上的一行行。这里全是纯函数：给什么数据出什么行，测试直接喂样例。

public enum SysInfo {
    /// 马上就有的那部分（进程内的调用，几十毫秒）
    public static func quick() -> SysInfoReport { report(live: .read(), profile: nil) }

    /// 完整的：再起几个子进程读固件版本、蓝牙、雷雳、音频、安全状态（1 秒左右）
    public static func full() -> SysInfoReport { report(live: .read(), profile: .load()) }

    /// profile 为 nil 时只有马上读得到的那部分（complete = false）
    public static func report(live: SysInfoLive, profile: SysInfoProfile?) -> SysInfoReport {
        var sections: [SysInfoSection] = [
            hardware(live.machine, profile), software(live.system, now: live.now), processor(live.machine),
            memory(live.machine, profile), graphics(live, profile), storage(live.volumes, profile), network(live.network, live.system),
        ]
        if let battery = live.battery { sections.append(power(battery, lowPowerMode: live.lowPowerMode)) }
        sections.append(security(live.system, profile))
        if let s = profile?.bluetooth() { sections.append(s) }
        let usbSection = usb(live.usb)
        if !usbSection.isEmpty { sections.append(usbSection) }
        if let s = profile?.thunderbolt() { sections.append(s) }
        if let s = profile?.audio() { sections.append(s) }
        if let s = profile?.camera() { sections.append(s) }
        sections = sections.filter { !$0.isEmpty }
        // 设备、卷宗的名字里常带着用户的名字（“某某的 AirPods”）：默认把那一段打码
        SysInfoPrivacy.apply(to: &sections, tokens: SysInfoPrivacy.tokens(
            fullName: live.system.userFullName, userName: live.system.userName, computerName: live.system.computerName))
        return SysInfoReport(generatedAt: live.now, overview: overview(live, profile), sections: sections, complete: profile != nil)
    }

    // MARK: 概览

    static func modelName(_ m: SysInfoMachine, _ profile: SysInfoProfile?) -> String {
        m.productName ?? profile?.machineName ?? m.modelIdentifier
    }

    static func overview(_ live: SysInfoLive, _ profile: SysInfoProfile?) -> SysInfoOverview {
        let m = live.machine
        let name = modelName(m, profile)
        let startup = live.volumes.first { $0.kind == .startup }
        return SysInfoOverview(
            modelName: name, modelIdentifier: m.modelIdentifier, chip: m.chip, memoryBytes: m.memoryBytes,
            storageBytes: startup?.total ?? 0, osVersion: "macOS \(live.system.osVersion)", osBuild: live.system.osBuild,
            bootTime: live.system.bootTime, serial: m.serial,
            symbol: SysInfoText.deviceSymbol(modelName: name, modelIdentifier: m.modelIdentifier, hasBattery: m.hasBattery))
    }

    // MARK: 硬件

    static func hardware(_ m: SysInfoMachine, _ profile: SysInfoProfile?) -> SysInfoSection {
        var items = [
            SysInfoItem("hardware.model", L("型号名称"), modelName(m, profile)),
            SysInfoItem("hardware.identifier", L("型号标识符"), m.modelIdentifier),
            SysInfoItem("hardware.chip", L("芯片"), m.chip),
            SysInfoItem("hardware.cores", L("核心数"), coreSummary(m)),
            SysInfoItem("hardware.memory", L("内存"), ByteFormat.memory(m.memoryBytes)),
        ]
        let extra = profile?.hardwareItems() ?? []
        items += extra.filter { !$0.sensitive }
        if let serial = m.serial { items.append(SysInfoItem("hardware.serial", L("序列号"), serial, sensitive: true)) }
        if let uuid = m.hardwareUUID { items.append(SysInfoItem("hardware.uuid", L("硬件 UUID"), uuid, sensitive: true)) }
        items += extra.filter(\.sensitive)
        return SysInfoSection(.hardware, items: items)
    }

    /// “30 核（10 超级核 + 20 性能核）”；不分组的（Intel）是“8 核”
    static func coreSummary(_ m: SysInfoMachine) -> String {
        let total = max(m.physicalCores, m.coreGroups.reduce(0) { $0 + $1.count })
        guard !m.coreGroups.isEmpty else { return L("\(total) 核") }
        return L("\(total) 核（\(m.coreGroups.map { "\($0.count) \($0.title)" }.joined(separator: " + "))）")
    }

    // MARK: 系统

    static func software(_ s: SysInfoSystem, now: Date) -> SysInfoSection {
        var items = [
            SysInfoItem("software.version", L("系统版本"), "macOS \(s.osVersion)"),
        ]
        if !s.osBuild.isEmpty { items.append(SysInfoItem("software.build", L("版本号"), s.osBuild)) }
        if !s.kernel.isEmpty {
            items.append(SysInfoItem("software.kernel", L("内核"), s.xnu.map { "\(s.kernel) (\($0))" } ?? s.kernel))
        }
        var bootVolume = SysInfoItem("software.bootVolume", L("启动卷宗"), s.bootVolume)
        bootVolume.maskedValue = SysInfoPrivacy.ownerMasked(s.bootVolume)
        items.append(bootVolume)
        items.append(SysInfoItem("software.bootMode", L("启动模式"), s.safeBoot ? L("安全模式") : L("正常"), tone: s.safeBoot ? .warn : nil))
        if let boot = s.bootTime {
            items.append(SysInfoItem("software.bootTime", L("开机时间"), DateText.full(boot)))
            items.append(SysInfoItem("software.uptime", L("已运行"), SysInfoText.duration(now.timeIntervalSince(boot))))
        }
        if let name = s.computerName { items.append(SysInfoItem("software.computerName", L("电脑名称"), name, sensitive: true)) }
        let user = s.userFullName.isEmpty || s.userFullName == s.userName ? s.userName : L("\(s.userFullName)（\(s.userName)）")
        if !user.isEmpty { items.append(SysInfoItem("software.user", L("用户"), user, sensitive: true)) }
        if let language = s.language { items.append(SysInfoItem("software.language", L("系统语言"), language)) }
        if let region = s.region { items.append(SysInfoItem("software.region", L("地区"), region)) }
        items.append(SysInfoItem("software.timeZone", L("时区"), s.timeZone))
        return SysInfoSection(.software, items: items)
    }

    // MARK: 处理器

    static func processor(_ m: SysInfoMachine) -> SysInfoSection {
        var items = [
            SysInfoItem("processor.name", L("名称"), m.chip),
            SysInfoItem("processor.architecture", L("架构"), m.architecture),
            SysInfoItem("processor.physical", L("物理核心"), "\(m.physicalCores)"),
        ]
        for (index, group) in m.coreGroups.enumerated() {
            items.append(SysInfoItem("processor.group\(index)", group.title, "\(group.count)"))
        }
        if m.logicalCores != m.physicalCores {
            items.append(SysInfoItem("processor.logical", L("逻辑核心"), "\(m.logicalCores)"))
        }
        if let hz = m.frequencyHz, hz > 0 {
            items.append(SysInfoItem("processor.frequency", L("主频"), String(format: "%.2f GHz", Double(hz) / 1_000_000_000)))
        }
        // 每组核心各有一套缓存
        for (index, set) in m.caches.enumerated() {
            let who = index < m.coreGroups.count ? m.coreGroups[index].title : ""
            let prefix = "processor.cache\(index)"
            func label(_ level: String) -> String { who.isEmpty ? L("\(level) 缓存") : L("\(who) \(level) 缓存") }
            if set.l1i > 0 || set.l1d > 0 {
                items.append(SysInfoItem("\(prefix).l1", label("L1"),
                                         L("指令 \(ByteFormat.binary(set.l1i)) + 数据 \(ByteFormat.binary(set.l1d))")))
            }
            if set.l2 > 0 { items.append(SysInfoItem("\(prefix).l2", label("L2"), ByteFormat.binary(set.l2))) }
            if set.l3 > 0 { items.append(SysInfoItem("\(prefix).l3", label("L3"), ByteFormat.binary(set.l3))) }
        }
        if m.architecture.hasPrefix("arm") {
            items.append(SysInfoItem("processor.rosetta", "Rosetta 2", m.rosettaInstalled ? L("已安装") : L("未安装")))
        }
        return SysInfoSection(.processor, items: items)
    }

    // MARK: 内存

    static func memory(_ m: SysInfoMachine, _ profile: SysInfoProfile?) -> SysInfoSection {
        var items = [SysInfoItem("memory.total", L("容量"), ByteFormat.memory(m.memoryBytes))]
        let extra = profile?.memory()
        items += extra?.items ?? []
        if m.pageSize > 0 { items.append(SysInfoItem("memory.pageSize", L("页大小"), ByteFormat.binary(m.pageSize))) }
        items.append(SysInfoItem("memory.swap", L("交换空间"),
                                 m.swapTotal > 0 ? L("已用 \(ByteFormat.string(m.swapUsed)) / \(ByteFormat.string(m.swapTotal))") : L("没在用")))
        return SysInfoSection(.memory, items: items, blocks: extra?.blocks ?? [])
    }

    // MARK: 图形与显示器

    static func graphics(_ live: SysInfoLive, _ profile: SysInfoProfile?) -> SysInfoSection {
        var section = SysInfoSection(.graphics)
        let gpus = profile?.gpus() ?? []
        if gpus.count == 1, let g = gpus.first {
            section.items.append(SysInfoItem("graphics.gpu0.name", L("图形处理器"), g.name))
            section.items += g.items
        } else if gpus.count > 1 {
            // 几块显卡（Intel 的机器：集成 + 独立）：每块一小块
            for (index, g) in gpus.enumerated() {
                section.blocks.append(SysInfoBlock(id: "graphics.gpu\(index)", title: g.name, badge: L("图形处理器"), items: g.items))
            }
        } else if let g = live.gpu {
            section.items.append(SysInfoItem("graphics.gpu0.name", L("图形处理器"), g.name))
            if let cores = g.cores { section.items.append(SysInfoItem("graphics.gpu0.cores", L("图形处理器核心"), L("\(cores) 核"))) }
        }
        for (index, d) in live.displays.enumerated() {
            section.blocks.append(display(d, index: index, extra: profile?.displayItems(displayID: d.id, idPrefix: "graphics.display\(index)") ?? []))
        }
        return section
    }

    static func display(_ d: SysInfoDisplay, index: Int, extra: [SysInfoItem] = []) -> SysInfoBlock {
        let id = "graphics.display\(index)"
        var items = [
            SysInfoItem("\(id).type", L("类型"), d.isBuiltin ? L("内建显示器") : L("外接显示器")),
            SysInfoItem("\(id).resolution", L("分辨率"), "\(d.pixelWidth) × \(d.pixelHeight)"),
        ]
        // 界面按多大来排：和实际像素不一样时才说（HiDPI）
        if d.pointWidth > 0, d.pointWidth != d.pixelWidth || d.pointHeight != d.pixelHeight {
            let scale = Double(d.pixelWidth) / Double(d.pointWidth)
            let scaleText = scale == scale.rounded() ? "\(Int(scale))x" : String(format: "%.2fx", scale)
            items.append(SysInfoItem("\(id).looksLike", L("显示为"), L("\(d.pointWidth) × \(d.pointHeight)（HiDPI \(scaleText)）")))
        }
        if d.refreshRate > 0 { items.append(SysInfoItem("\(id).refresh", L("刷新率"), SysInfoText.hertz(d.refreshRate))) }
        if let inches = SysInfoText.diagonalInches(widthMM: d.widthMM, heightMM: d.heightMM) {
            let rounded = (inches * 10).rounded() / 10
            let size = rounded == rounded.rounded() ? "\(Int(rounded))" : String(format: "%.1f", rounded)
            // 显示器自己报的尺寸只精确到厘米，所以是“约”
            if let ppi = SysInfoText.pixelsPerInch(pixelWidth: d.pixelWidth, pixelHeight: d.pixelHeight, inches: inches) {
                items.append(SysInfoItem("\(id).size", L("尺寸"), L("约 \(size) 英寸（\(ppi) ppi）")))
            } else {
                items.append(SysInfoItem("\(id).size", L("尺寸"), L("约 \(size) 英寸")))
            }
        }
        if d.rotation != 0 { items.append(SysInfoItem("\(id).rotation", L("旋转"), "\(Int(d.rotation))°")) }
        if let profile = d.colorProfile { items.append(SysInfoItem("\(id).color", L("颜色描述文件"), profile)) }
        if d.isMirror { items.append(SysInfoItem("\(id).mirror", L("镜像"), L("镜像着另一台显示器"))) }
        items += extra
        return .named(id: id, name: d.name, badge: d.isMain ? L("主显示器") : nil, items: items)
    }

    // MARK: 存储

    static func storage(_ volumes: [VolumeInfo], _ profile: SysInfoProfile?) -> SysInfoSection {
        var section = SysInfoSection(.storage)
        section.blocks += profile?.nvmeBlocks() ?? []
        for (index, v) in volumes.enumerated() {
            let id = "storage.volume\(index)"
            var items = [
                SysInfoItem("\(id).capacity", L("容量"), ByteFormat.string(v.total)),
                SysInfoItem("\(id).free", L("可用空间"), L("\(ByteFormat.string(v.free))（\(v.freePercent)%）"), tone: v.isLow ? .warn : nil),
                SysInfoItem("\(id).fileSystem", L("文件系统"), v.fileSystemName),
            ]
            if let connection = v.connection { items.append(SysInfoItem("\(id).connection", L("连接方式"), connection)) }
            items += profile?.driveItems(mountPath: v.mountPath, idPrefix: id) ?? []
            if v.isReadOnly { items.append(SysInfoItem("\(id).readOnly", L("只读"), SysInfoText.yesNo(true))) }
            var mount = SysInfoItem("\(id).mount", L("挂载位置"), v.mountPath)
            // 挂载位置里就是卷宗的名字：名字要打码的，这里也一样
            if let masked = SysInfoPrivacy.ownerMasked(v.name), v.mountPath.contains(v.name) {
                mount.maskedValue = v.mountPath.replacingOccurrences(of: v.name, with: masked)
            }
            items.append(mount)
            section.blocks.append(.named(id: id, name: v.name, badge: Volumes.kindName(v.kind), items: items))
        }
        return section
    }

    // MARK: 网络

    static func network(_ n: SysInfoNetwork, _ system: SysInfoSystem) -> SysInfoSection {
        var section = SysInfoSection(.network)
        if let host = system.localHostName { section.items.append(SysInfoItem("network.hostName", L("本地主机名"), host, sensitive: true)) }
        if let primary = n.primaryInterface {
            let name = n.interfaces.first { $0.bsdName == primary }?.displayName
            var item = SysInfoItem("network.primary", L("当前上网的接口"), name.map { L("\($0)（\(primary)）") } ?? primary)
            if let name, let masked = SysInfoPrivacy.ownerMasked(name) { item.maskedValue = L("\(masked)（\(primary)）") }
            section.items.append(item)
        }
        if let router = n.router { section.items.append(SysInfoItem("network.router", L("路由器"), router, sensitive: true)) }
        if !n.dns.isEmpty {
            section.items.append(SysInfoItem("network.dns", L("DNS 服务器"), n.dns.joined(separator: ", "), sensitive: true))
        }
        // 连着的在前（当前上网的那个排第一），没连着的硬件端口在后
        let ordered = n.interfaces.enumerated().sorted { a, b in
            func rank(_ i: SysInfoInterface) -> Int { i.bsdName == n.primaryInterface ? 0 : (i.hasAddress ? 1 : 2) }
            return (rank(a.element), a.offset) < (rank(b.element), b.offset)
        }.map(\.element)
        // 连着的每个一块；没连着的硬件端口（一台 Mac Studio 上有十几个）挤在一块里，一行一个
        var idle: [SysInfoItem] = []
        for i in ordered {
            let wifi = n.wifi?.interface == i.bsdName ? n.wifi : nil
            if i.hasAddress || wifi != nil {
                section.blocks.append(interface(i, wifi: wifi))
            } else {
                let name = i.displayName.map { $0.contains(i.bsdName) ? $0 : L("\($0)（\(i.bsdName)）") } ?? i.bsdName
                idle.append(.named("network.\(i.bsdName).mac", name, i.mac.flatMap { $0.isEmpty ? nil : $0 } ?? "—",
                                        sensitive: !(i.mac ?? "").isEmpty))
            }
        }
        if !idle.isEmpty {
            section.blocks.append(SysInfoBlock(id: "network.idle", title: L("没连着的端口"), badge: L("MAC 地址"), items: idle))
        }
        return section
    }

    static func interface(_ i: SysInfoInterface, wifi: SysInfoWiFi?) -> SysInfoBlock {
        let id = "network.\(i.bsdName)"
        var items: [SysInfoItem] = [SysInfoItem("\(id).device", L("设备"), i.bsdName)]
        for (n, address) in i.ipv4.enumerated() {
            items.append(SysInfoItem("\(id).ipv4.\(n)", L("IPv4 地址"), address, sensitive: true))
        }
        if !i.ipv4.isEmpty, let mask = i.netmask { items.append(SysInfoItem("\(id).netmask", L("子网掩码"), mask)) }
        for (n, address) in i.ipv6.prefix(3).enumerated() {
            items.append(SysInfoItem("\(id).ipv6.\(n)", L("IPv6 地址"), address, sensitive: true))
        }
        if let w = wifi {
            if !w.powerOn {
                items.append(SysInfoItem("\(id).wifi.power", "Wi-Fi", L("已关闭")))
            } else if i.hasAddress {
                if let ssid = w.ssid, !ssid.isEmpty { items.append(SysInfoItem("\(id).wifi.ssid", L("网络名称"), ssid, sensitive: true)) }
                if let mode = wifiMode(w.phyMode) { items.append(SysInfoItem("\(id).wifi.mode", L("无线标准"), mode)) }
                if w.channel > 0 { items.append(SysInfoItem("\(id).wifi.channel", L("信道"), wifiChannel(w))) }
                if let security = wifiSecurity(w.security) { items.append(SysInfoItem("\(id).wifi.security", L("安全性"), security)) }
                if w.rssi != 0 {
                    items.append(SysInfoItem("\(id).wifi.signal", L("信号 / 噪声"), "\(w.rssi) dBm / \(w.noise) dBm"))
                }
                if w.transmitRate > 0 {
                    items.append(SysInfoItem("\(id).wifi.rate", L("发送速率"), SysInfoText.bitRate(w.transmitRate * 1_000_000)))
                }
                if let country = w.countryCode, !country.isEmpty { items.append(SysInfoItem("\(id).wifi.country", L("国家 / 地区代码"), country)) }
            }
        } else if i.isUp, i.linkSpeed > 0, i.type != "IEEE80211" {
            items.append(SysInfoItem("\(id).speed", L("速率"), SysInfoText.bitRate(i.linkSpeed)))
        }
        if i.mtu > 0 { items.append(SysInfoItem("\(id).mtu", "MTU", "\(i.mtu)")) }
        if let mac = i.mac, !mac.isEmpty { items.append(SysInfoItem("\(id).mac", L("MAC 地址"), mac, sensitive: true)) }
        let title = i.displayName ?? interfaceTitle(i.bsdName)
        return .named(id: id, name: title, badge: i.hasAddress ? L("已连接") : L("未连接"), items: items)
    }

    /// 系统设置里没有的接口，按名字猜是什么
    static func interfaceTitle(_ bsdName: String) -> String {
        if bsdName.hasPrefix("utun") || bsdName.hasPrefix("ipsec") || bsdName.hasPrefix("ppp") { return "VPN" }
        if bsdName.hasPrefix("bridge") || bsdName.hasPrefix("vmenet") || bsdName.hasPrefix("vmnet") { return L("虚拟网桥") }
        return bsdName
    }

    static func wifiMode(_ mode: Int) -> String? {
        switch mode {
        case 1: return "802.11a"
        case 2: return "802.11b"
        case 3: return "802.11g"
        case 4: return "802.11n (Wi-Fi 4)"
        case 5: return "802.11ac (Wi-Fi 5)"
        case 6: return "802.11ax (Wi-Fi 6)"
        case 7: return "802.11be (Wi-Fi 7)"
        default: return nil
        }
    }

    /// “149（5 GHz，80 MHz）”
    static func wifiChannel(_ w: SysInfoWiFi) -> String {
        let band = [1: "2.4 GHz", 2: "5 GHz", 3: "6 GHz"][w.band]
        let width = [1: "20 MHz", 2: "40 MHz", 3: "80 MHz", 4: "160 MHz", 5: "320 MHz"][w.width]
        let detail = [band, width].compactMap { $0 }
        return detail.isEmpty ? "\(w.channel)" : L("\(w.channel)（\(detail.joined(separator: L("，")))）")
    }

    /// CoreWLAN 的 CWSecurity
    static func wifiSecurity(_ security: Int) -> String? {
        switch security {
        case 0: return L("无（开放网络）")
        case 1: return "WEP"
        case 2: return L("WPA 个人级")
        case 3: return L("WPA / WPA2 个人级")
        case 4: return L("WPA2 个人级")
        case 5: return L("个人级")
        case 6: return L("动态 WEP")
        case 7: return L("WPA 企业级")
        case 8: return L("WPA / WPA2 企业级")
        case 9: return L("WPA2 企业级")
        case 10: return L("企业级")
        case 11: return L("WPA3 个人级")
        case 12: return L("WPA3 企业级")
        case 13: return L("WPA2 / WPA3 个人级")
        case 14, 15: return "OWE"
        default: return nil
        }
    }

    // MARK: 电池

    static func power(_ b: [String: SysInfoValue], lowPowerMode: Bool) -> SysInfoSection {
        var items: [SysInfoItem] = []
        let design = b["DesignCapacity"]?.intValue ?? 0
        // Apple 芯片的 MaxCapacity / CurrentCapacity 是百分比，真正的毫安时在 AppleRaw… 里；Intel 的直接就是毫安时
        let rawMax = b["AppleRawMaxCapacity"]?.intValue ?? b["NominalChargeCapacity"]?.intValue
            ?? ((b["MaxCapacity"]?.intValue ?? 0) > 100 ? b["MaxCapacity"]?.intValue : nil)
        let rawCurrent = b["AppleRawCurrentCapacity"]?.intValue
            ?? ((b["MaxCapacity"]?.intValue ?? 0) > 100 ? b["CurrentCapacity"]?.intValue : nil)
        if let max = rawMax, max > 0, let current = rawCurrent {
            items.append(SysInfoItem("power.level", L("电量"), "\(min(100, Int((Double(current) / Double(max) * 100).rounded())))%"))
        } else if let percent = b["CurrentCapacity"]?.intValue, percent <= 100 {
            items.append(SysInfoItem("power.level", L("电量"), "\(percent)%"))
        }
        let charging = b["IsCharging"]?.boolValue ?? false
        let plugged = b["ExternalConnected"]?.boolValue ?? false
        let full = b["FullyCharged"]?.boolValue ?? false
        items.append(SysInfoItem("power.state", L("状态"),
                                 charging ? L("正在充电") : (plugged ? (full ? L("已充满") : L("接着电源，没在充电")) : L("用电池供电"))))
        if let cycles = b["CycleCount"]?.intValue {
            let rated = b["DesignCycleCount9C"]?.intValue ?? 0
            items.append(SysInfoItem("power.cycles", L("循环次数"), rated > 0 ? L("\(cycles)（设计寿命 \(rated) 次）") : "\(cycles)"))
        }
        if let max = rawMax, max > 0, design > 0 {
            let health = min(100, Int((Double(max) / Double(design) * 100).rounded()))
            items.append(SysInfoItem("power.health", L("最大容量"), "\(health)%", tone: health < 80 ? .warn : .good))
            items.append(SysInfoItem("power.capacity", L("当前 / 设计容量"), "\(max) mAh / \(design) mAh"))
        }
        if let t = b["Temperature"]?.intValue, t > 0 {
            items.append(SysInfoItem("power.temperature", L("温度"), String(format: "%.1f °C", Double(t) / 100)))
        }
        if let mv = b["Voltage"]?.intValue, mv > 0 {
            items.append(SysInfoItem("power.voltage", L("电压"), String(format: "%.2f V", Double(mv) / 1000)))
        }
        if plugged {
            let watts = b["AdapterWatts"]?.intValue ?? 0
            let name = b["AdapterName"]?.stringValue
            let text = [name, watts > 0 ? "\(watts) W" : nil].compactMap { $0 }.joined(separator: " · ")
            items.append(SysInfoItem("power.adapter", L("电源适配器"), text.isEmpty ? L("已连接") : text))
        }
        items.append(SysInfoItem("power.lowPower", L("低电量模式"), SysInfoText.onOff(lowPowerMode)))
        if let serial = b["Serial"]?.stringValue ?? b["BatterySerialNumber"]?.stringValue {
            items.append(SysInfoItem("power.serial", L("电池序列号"), serial, sensitive: true))
        }
        return SysInfoSection(.power, items: items)
    }

    // MARK: 安全

    static func security(_ s: SysInfoSystem, _ profile: SysInfoProfile?) -> SysInfoSection {
        var items = profile?.securityItems() ?? []
        let labels: [(String, String)] = [
            ("AutomaticCheckEnabled", L("自动检查更新")), ("AutomaticDownload", L("自动下载更新")),
            ("AutomaticallyInstallMacOSUpdates", L("自动安装 macOS 更新")), ("CriticalUpdateInstall", L("自动安装安全响应和系统文件")),
        ]
        for (key, label) in labels {
            guard let on = s.updates[key] else { continue }
            items.append(SysInfoItem("security.update.\(key)", label, SysInfoText.onOff(on), tone: on ? .good : .warn))
        }
        if let version = s.xprotectVersion { items.append(SysInfoItem("security.xprotect", L("XProtect 版本"), version)) }
        return SysInfoSection(.security, items: items)
    }

    // MARK: USB

    static func usb(_ devices: [SysInfoUSBDevice]) -> SysInfoSection {
        var section = SysInfoSection(.usb)
        for (index, d) in devices.enumerated() {
            var parts: [String] = []
            if let vendor = d.vendor, !vendor.isEmpty, !d.name.localizedCaseInsensitiveContains(vendor) { parts.append(vendor) }
            if d.isHub { parts.append(L("集线器")) }
            if d.speed > 0 { parts.append(SysInfoText.bitRate(d.speed)) }
            if let v = d.vendorID, let p = d.productID { parts.append(String(format: "%04x:%04x", v, p)) }
            section.items.append(.named("usb.device\(index)", d.name, parts.isEmpty ? L("已连接") : parts.joined(separator: " · ")))
        }
        return section
    }
}
