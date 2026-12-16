import Foundation

// 要起子进程才读得到的那部分：system_profiler（固件版本、内存颗粒、显卡、硬盘、蓝牙、雷雳、音频、摄像头、安全启动、防火墙）、
// fdesetup（文件保险箱）、spctl（门禁）。几个进程一起跑，整个下来 1 秒左右。
//
// system_profiler -json 里的值有两种：一种是 spdisplays_yes、integrity_enabled 这样的代号（不随系统语言变），
// 一种是直接给人看的字（Verified、Yes）。认得的代号换成我们自己的说法；不认得的原样显示——
// 宁可露一个英文词，也不把读到的东西吞掉。

public struct SysInfoProfile: @unchecked Sendable {
    /// 数据类型（SPHardwareDataType……）→ 那一段。读完就不再改
    let data: [String: Any]
    /// 文件保险箱开没开；读不到是 nil
    public var fileVault: Bool?
    /// 门禁（Gatekeeper）开没开
    public var gatekeeper: Bool?

    public init(json: [Data] = [], fileVault: Bool? = nil, gatekeeper: Bool? = nil) {
        var merged: [String: Any] = [:]
        for chunk in json {
            guard let object = try? JSONSerialization.jsonObject(with: chunk) as? [String: Any] else { continue }
            merged.merge(object) { _, new in new }
        }
        data = merged
        self.fileVault = fileVault
        self.gatekeeper = gatekeeper
    }

    /// 一次读哪些：分成三组各起一个进程（一组里的类型是挨个读的）
    static let groups: [[String]] = [
        ["SPHardwareDataType", "SPSoftwareDataType", "SPMemoryDataType", "SPiBridgeDataType", "SPFirewallDataType", "SPNVMeDataType"],
        ["SPDisplaysDataType", "SPStorageDataType", "SPBluetoothDataType"],
        ["SPThunderboltDataType", "SPAudioDataType", "SPCameraDataType"],
    ]

    /// 读一遍（阻塞，1 秒左右；不要在主线程上调）
    public static func load(timeout: TimeInterval = 20) -> SysInfoProfile {
        let chunks = Locked<[Data]>([])
        let flags = Locked<(fileVault: Bool?, gatekeeper: Bool?)>((nil, nil))
        DispatchQueue.concurrentPerform(iterations: groups.count + 2) { index in
            if index < groups.count {
                let r = Shell.run("/usr/sbin/system_profiler", ["-json"] + groups[index], timeout: timeout)
                if r.ok, let d = r.stdout.data(using: .utf8) { chunks.withLock { $0.append(d) } }
            } else if index == groups.count {
                let r = Shell.run("/usr/bin/fdesetup", ["status"], timeout: 5)
                let value = fileVaultState(r.stdout)
                flags.withLock { $0.fileVault = value }
            } else {
                let r = Shell.run("/usr/sbin/spctl", ["--status"], timeout: 5)
                let value = gatekeeperState(r.stdout + r.stderr)
                flags.withLock { $0.gatekeeper = value }
            }
        }
        let f = flags.withLock { $0 }
        return SysInfoProfile(json: chunks.withLock { $0 }, fileVault: f.fileVault, gatekeeper: f.gatekeeper)
    }

    /// `fdesetup status` 的输出：“FileVault is On.” / “FileVault is Off.”
    static func fileVaultState(_ output: String) -> Bool? {
        let text = output.lowercased()
        if text.contains("filevault is on") { return true }
        if text.contains("filevault is off") { return false }
        return nil
    }

    /// `spctl --status` 的输出：“assessments enabled” / “assessments disabled”
    static func gatekeeperState(_ output: String) -> Bool? {
        let text = output.lowercased()
        if text.contains("assessments enabled") { return true }
        if text.contains("assessments disabled") { return false }
        return nil
    }

    // MARK: 取值

    func list(_ type: String) -> [[String: Any]] { data[type] as? [[String: Any]] ?? [] }

    /// 数字和字符串都当字符串拿；空的、只有空格的算没有
    static func text(_ value: Any?) -> String? {
        switch value {
        case let s as String:
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        case let n as NSNumber:
            return n.stringValue
        default:
            return nil
        }
    }

    static func number(_ value: Any?) -> Int64? {
        if let n = value as? NSNumber { return n.int64Value }
        if let s = value as? String { return Int64(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    /// yes / no 这一类：spdisplays_yes、spaudio_yes、Yes、TRUE、attrib_on、Enabled
    static func flag(_ value: Any?) -> Bool? {
        guard let t = text(value)?.lowercased() else { return nil }
        let word = t.split(separator: "_").last.map(String.init) ?? t
        if ["yes", "true", "on", "enabled"].contains(word) { return true }
        if ["no", "false", "off", "disabled"].contains(word) { return false }
        return nil
    }

    // MARK: 硬件

    /// “Mac Studio”（没有年份 / 芯片的短名字）
    public var machineName: String? { Self.text(list("SPHardwareDataType").first?["machine_name"]) }

    /// 型号编号、固件版本这些只有 system_profiler 有的
    public func hardwareItems() -> [SysInfoItem] {
        guard let h = list("SPHardwareDataType").first else { return [] }
        var items: [SysInfoItem] = []
        if let v = Self.text(h["model_number"]) { items.append(SysInfoItem("hardware.modelNumber", L("型号编号"), v)) }
        if let v = Self.text(h["boot_rom_version"]) { items.append(SysInfoItem("hardware.firmware", L("系统固件版本"), v)) }
        if let v = Self.text(h["os_loader_version"]) { items.append(SysInfoItem("hardware.osLoader", L("OS Loader 版本"), v)) }
        if let v = Self.text(h["SMC_version_system"]) { items.append(SysInfoItem("hardware.smc", L("SMC 版本"), v)) }
        if let v = Self.text(h["provisioning_UDID"]) { items.append(SysInfoItem("hardware.udid", L("预置 UDID"), v, sensitive: true)) }
        return items
    }

    // MARK: 内存

    /// 类型、制造商；Intel 的机器每条内存一块
    public func memory() -> (items: [SysInfoItem], blocks: [SysInfoBlock]) {
        var items: [SysInfoItem] = []
        var blocks: [SysInfoBlock] = []
        for entry in list("SPMemoryDataType") {
            if let v = Self.text(entry["dimm_type"]) { items.append(SysInfoItem("memory.type", L("类型"), v)) }
            if let v = Self.text(entry["dimm_manufacturer"]) { items.append(SysInfoItem("memory.manufacturer", L("制造商"), v)) }
            if let v = Self.flag(entry["is_memory_upgradeable"]) { items.append(SysInfoItem("memory.upgradeable", L("可升级"), SysInfoText.yesNo(v))) }
            for (index, slot) in (entry["_items"] as? [[String: Any]] ?? []).enumerated() {
                var rows: [SysInfoItem] = []
                let id = "memory.slot\(index)"
                if let v = Self.text(slot["dimm_size"]) { rows.append(SysInfoItem("\(id).size", L("容量"), v)) }
                if let v = Self.text(slot["dimm_type"]) { rows.append(SysInfoItem("\(id).type", L("类型"), v)) }
                if let v = Self.text(slot["dimm_speed"]) { rows.append(SysInfoItem("\(id).speed", L("速度"), v)) }
                if let v = Self.text(slot["dimm_manufacturer"]) { rows.append(SysInfoItem("\(id).manufacturer", L("制造商"), v)) }
                if let v = Self.text(slot["dimm_part_number"]) { rows.append(SysInfoItem("\(id).part", L("部件号"), v)) }
                if !rows.isEmpty {
                    blocks.append(SysInfoBlock(id: id, title: Self.text(slot["_name"]) ?? L("插槽 \(index + 1)"), items: rows))
                }
            }
        }
        return (items, blocks)
    }

    // MARK: 显卡和显示器

    public struct GPU: Equatable {
        public var name: String
        public var items: [SysInfoItem]
    }

    public func gpus() -> [GPU] {
        list("SPDisplaysDataType").enumerated().compactMap { index, g in
            guard let name = Self.text(g["sppci_model"]) ?? Self.text(g["_name"]) else { return nil }
            let id = "graphics.gpu\(index)"
            var items: [SysInfoItem] = []
            if let v = Self.text(g["sppci_cores"]) { items.append(SysInfoItem("\(id).cores", L("图形处理器核心"), L("\(v) 核"))) }
            if let v = Self.text(g["spdisplays_vendor"]) {
                items.append(SysInfoItem("\(id).vendor", L("厂商"), Self.strip(v, "sppci_vendor_")))
            }
            if let v = Self.text(g["spdisplays_vram"]) ?? Self.text(g["_spdisplays_vram"]) ?? Self.text(g["spdisplays_vram_shared"]) {
                items.append(SysInfoItem("\(id).vram", L("显存"), v))
            }
            if let v = Self.text(g["spdisplays_mtlgpufamilysupport"]) {
                items.append(SysInfoItem("\(id).metal", "Metal", Self.metal(v)))
            }
            return GPU(name: name, items: items)
        }
    }

    /// spdisplays_metal4 → “Metal 4”
    static func metal(_ token: String) -> String {
        let t = strip(token, "spdisplays_")
        if t.lowercased().hasPrefix("metal"), let n = Int(t.dropFirst(5)) { return L("支持 Metal \(n)") }
        if t.lowercased() == "metalsupported" || t.lowercased() == "supported" { return L("支持") }
        return t
    }

    static func strip(_ value: String, _ prefix: String) -> String {
        value.hasPrefix(prefix) ? String(value.dropFirst(prefix.count)) : value
    }

    /// 某台显示器只有 system_profiler 知道的：出厂时间、序列号
    public func displayItems(displayID: UInt32, idPrefix: String) -> [SysInfoItem] {
        for g in list("SPDisplaysDataType") {
            for d in g["spdisplays_ndrvs"] as? [[String: Any]] ?? [] {
                guard Self.number(d["_spdisplays_displayID"]) == Int64(displayID) else { continue }
                var items: [SysInfoItem] = []
                if let year = Self.number(d["_spdisplays_display-year"]), year > 1990 {
                    if let week = Self.number(d["_spdisplays_display-week"]), week > 0, week <= 53 {
                        items.append(SysInfoItem("\(idPrefix).made", L("出厂时间"), L("\(String(year)) 年第 \(week) 周")))
                    } else {
                        items.append(SysInfoItem("\(idPrefix).made", L("出厂时间"), L("\(String(year)) 年")))
                    }
                }
                if let serial = Self.text(d["_spdisplays_display-serial-number"]), serial != "0" {
                    items.append(SysInfoItem("\(idPrefix).serial", L("序列号"), serial, sensitive: true))
                }
                return items
            }
        }
        return []
    }

    // MARK: 存储

    /// 这个挂载点的卷在哪块硬盘上：型号、固态 / 机械、接口、SMART
    public func driveItems(mountPath: String, idPrefix: String) -> [SysInfoItem] {
        guard let v = list("SPStorageDataType").first(where: { Self.text($0["mount_point"]) == mountPath }),
              let drive = v["physical_drive"] as? [String: Any] else { return [] }
        var items: [SysInfoItem] = []
        if let name = Self.text(drive["device_name"]) { items.append(SysInfoItem("\(idPrefix).drive", L("所在硬盘"), name)) }
        if let medium = Self.text(drive["medium_type"]) {
            items.append(SysInfoItem("\(idPrefix).medium", L("介质"), Self.medium(medium)))
        }
        if let smart = Self.text(drive["smart_status"]) { items.append(Self.smart("\(idPrefix).smart", smart)) }
        return items
    }

    static func medium(_ token: String) -> String {
        switch token.lowercased() {
        case "ssd": return L("固态硬盘")
        case "rotational", "hdd": return L("机械硬盘")
        default: return token
        }
    }

    static func smart(_ key: String, _ status: String) -> SysInfoItem {
        switch status.lowercased() {
        case "verified": return SysInfoItem(key, L("SMART 状态"), L("正常"), tone: .good)
        case "failing": return SysInfoItem(key, L("SMART 状态"), L("即将损坏"), tone: .warn)
        case "not supported": return SysInfoItem(key, L("SMART 状态"), L("不支持"))
        default: return SysInfoItem(key, L("SMART 状态"), status)
        }
    }

    /// NVMe 硬盘（内置的固态硬盘，和雷雳 / PCIe 硬盘盒里的）：型号、容量、固件、SMART、TRIM、序列号
    public func nvmeBlocks() -> [SysInfoBlock] {
        var blocks: [SysInfoBlock] = []
        for controller in list("SPNVMeDataType") {
            for d in controller["_items"] as? [[String: Any]] ?? [] {
                let id = "storage.nvme\(blocks.count)"
                var items: [SysInfoItem] = []
                if let bytes = Self.number(d["size_in_bytes"]), bytes > 0 {
                    items.append(SysInfoItem("\(id).size", L("容量"), ByteFormat.string(bytes)))
                }
                if let v = Self.text(d["device_revision"]) { items.append(SysInfoItem("\(id).firmware", L("固件版本"), v)) }
                if let v = Self.text(d["smart_status"]) { items.append(Self.smart("\(id).smart", v)) }
                if let v = Self.flag(d["spnvme_trim_support"]) { items.append(SysInfoItem("\(id).trim", "TRIM", v ? L("支持") : L("不支持"))) }
                if let v = Self.text(d["device_serial"]) { items.append(SysInfoItem("\(id).serial", L("序列号"), v, sensitive: true)) }
                guard !items.isEmpty else { continue }
                let model = Self.text(d["device_model"])
                // 雷雳硬盘盒里的盘在这里也写着“不可拆卸”，内置还是外置要看卷那边怎么说；没有挂着的卷时就不标
                var badge: String?
                if Self.flag(d["detachable_drive"]) == true {
                    badge = L("外置硬盘")
                } else if let model, let inside = isInternalDrive(named: model) {
                    badge = inside ? L("内置硬盘") : L("外置硬盘")
                }
                blocks.append(SysInfoBlock(id: id, title: model ?? Self.text(d["_name"]) ?? "NVMe", badge: badge, items: items))
            }
        }
        return blocks
    }

    /// 叫这个名字的硬盘是不是内置的（按挂着的卷所在的硬盘判断）
    func isInternalDrive(named model: String) -> Bool? {
        for v in list("SPStorageDataType") {
            guard let drive = v["physical_drive"] as? [String: Any], Self.text(drive["device_name"]) == model else { continue }
            if let inside = Self.flag(drive["is_internal_disk"]) { return inside }
        }
        return nil
    }

    // MARK: 蓝牙

    public func bluetooth() -> SysInfoSection? {
        guard let b = list("SPBluetoothDataType").first else { return nil }
        var section = SysInfoSection(.bluetooth)
        if let c = b["controller_properties"] as? [String: Any] {
            if let on = Self.flag(c["controller_state"]) {
                section.items.append(SysInfoItem("bluetooth.state", L("状态"), SysInfoText.onOff(on), tone: on ? .good : nil))
            }
            if let v = Self.text(c["controller_chipset"]) { section.items.append(SysInfoItem("bluetooth.chipset", L("芯片"), v)) }
            if let v = Self.text(c["controller_firmwareVersion"]) { section.items.append(SysInfoItem("bluetooth.firmware", L("固件版本"), v)) }
            if let v = Self.text(c["controller_transport"]) { section.items.append(SysInfoItem("bluetooth.transport", L("连接方式"), v)) }
            if let v = Self.text(c["controller_address"]) {
                section.items.append(SysInfoItem("bluetooth.address", L("地址"), v, sensitive: true))
            }
        }
        // 连着的每个一块；配对过、现在没连着的挤在一块里，一行一个
        for (index, device) in Self.devices(b["device_connected"]).enumerated() {
            let id = "bluetooth.device\(index)"
            var items: [SysInfoItem] = []
            let p = device.properties
            if let v = Self.text(p["device_minorType"]) { items.append(SysInfoItem("\(id).type", L("类型"), Self.bluetoothType(v))) }
            let battery = [("device_batteryLevelMain", ""), ("device_batteryLevelLeft", L("左")), ("device_batteryLevelRight", L("右")),
                           ("device_batteryLevelCase", L("充电盒"))]
                .compactMap { key, part -> String? in Self.text(p[key]).map { part.isEmpty ? $0 : "\(part) \($0)" } }
            if !battery.isEmpty { items.append(SysInfoItem("\(id).battery", L("电量"), battery.joined(separator: " · "))) }
            if let v = Self.text(p["device_firmwareVersion"]) { items.append(SysInfoItem("\(id).firmware", L("固件版本"), v)) }
            if let v = Self.text(p["device_rssi"]) { items.append(SysInfoItem("\(id).rssi", L("信号强度"), "\(v) dBm")) }
            if let v = Self.text(p["device_address"]) { items.append(SysInfoItem("\(id).address", L("地址"), v, sensitive: true)) }
            section.blocks.append(.named(id: id, name: device.name, badge: L("已连接"), items: items))
        }
        let idle = Self.devices(b["device_not_connected"])
        if !idle.isEmpty {
            let items = idle.enumerated().map { index, device in
                SysInfoItem.named("bluetooth.paired\(index)", device.name,
                            Self.text(device.properties["device_minorType"]).map(Self.bluetoothType) ?? L("未连接"))
            }
            section.blocks.append(SysInfoBlock(id: "bluetooth.paired", title: L("配对过，现在没连着"), items: items))
        }
        return section.isEmpty ? nil : section
    }

    /// 设备列表的形状是 [{"设备名": {属性}}]
    static func devices(_ value: Any?) -> [(name: String, properties: [String: Any])] {
        (value as? [[String: Any]] ?? []).flatMap { entry in
            entry.keys.sorted().compactMap { name in (entry[name] as? [String: Any]).map { (name, $0) } }
        }
    }

    static func bluetoothType(_ type: String) -> String {
        switch type.lowercased() {
        case "keyboard": return L("键盘")
        case "mouse": return L("鼠标")
        case "trackpad", "magic trackpad": return L("触控板")
        case "headphones": return L("耳机")
        case "headset": return L("耳麦")
        case "speaker", "loudspeaker": return L("音箱")
        case "gamepad", "game controller": return L("游戏手柄")
        case "phone", "smartphone": return L("手机")
        case "watch": return L("手表")
        default: return type
        }
    }

    // MARK: 雷雳

    public func thunderbolt() -> SysInfoSection? {
        var section = SysInfoSection(.thunderbolt)
        var ports: [(number: Int, block: SysInfoBlock)] = []
        for (index, bus) in list("SPThunderboltDataType").enumerated() {
            let id = "thunderbolt.port\(index)"
            // 端口自己的情况在 receptacle_<n>_tag 里
            let receptacle = bus.first { $0.key.hasPrefix("receptacle_") && $0.key.hasSuffix("_tag") }?.value as? [String: Any]
            let devices = Self.thunderboltDevices(bus["_items"])
            let number = receptacle.flatMap { Self.text($0["receptacle_id_key"]) } ?? "\(index + 1)"
            var items: [SysInfoItem] = []
            if let speed = receptacle.flatMap({ Self.text($0["current_speed_key"]) }) {
                items.append(SysInfoItem("\(id).speed", L("速率"), Self.speed(speed)))
            }
            for (n, d) in devices.enumerated() {
                let detail = [d.vendor, d.mode.map(Self.thunderboltMode), d.speed.map(Self.speed)].compactMap { $0 }
                items.append(.named("\(id).device\(n)", d.name, detail.isEmpty ? L("已连接") : detail.joined(separator: " · ")))
            }
            guard !items.isEmpty else { continue }
            ports.append((Int(number) ?? index + 1,
                          SysInfoBlock(id: id, title: L("\(number) 号端口"), badge: devices.isEmpty ? L("没接设备") : L("已连接"), items: items)))
        }
        // 系统是倒着列的（6、5、4……），按端口号排
        section.blocks = ports.enumerated().sorted { ($0.element.number, $0.offset) < ($1.element.number, $1.offset) }.map(\.element.block)
        return section.isEmpty ? nil : section
    }

    struct ThunderboltDevice: Equatable {
        var name: String
        var vendor: String?
        var mode: String?
        var speed: String?
    }

    /// 接着的设备（菊花链上的一起摊平）
    static func thunderboltDevices(_ value: Any?) -> [ThunderboltDevice] {
        var out: [ThunderboltDevice] = []
        for d in value as? [[String: Any]] ?? [] {
            let upstream = d.first { $0.key.hasPrefix("receptacle_upstream") }?.value as? [String: Any]
            out.append(ThunderboltDevice(name: text(d["device_name_key"]) ?? text(d["_name"]) ?? L("雷雳设备"),
                                         vendor: text(d["vendor_name_key"]), mode: text(d["mode_key"]),
                                         speed: upstream.flatMap { text($0["current_speed_key"]) }))
            out += thunderboltDevices(d["_items"])
        }
        return out
    }

    static func thunderboltMode(_ token: String) -> String {
        switch token.lowercased() {
        case "usb_four": return "USB4"
        case "usb_four_v2": return "USB4 v2"
        case "thunderbolt_three": return L("雷雳 3")
        case "thunderbolt_four": return L("雷雳 4")
        case "thunderbolt_five": return L("雷雳 5")
        default: return token.replacingOccurrences(of: "_", with: " ")
        }
    }

    /// “Up to 120 Gb/s” → “最高 120 Gb/s”
    static func speed(_ text: String) -> String {
        let prefix = "up to "
        if text.lowercased().hasPrefix(prefix) { return L("最高 \(String(text.dropFirst(prefix.count)))") }
        return text
    }

    // MARK: 音频和摄像头

    public func audio() -> SysInfoSection? {
        var section = SysInfoSection(.audio)
        let devices = list("SPAudioDataType").flatMap { $0["_items"] as? [[String: Any]] ?? [] }
        for (index, d) in devices.enumerated() {
            guard let name = Self.text(d["_name"]) else { continue }
            var parts: [String] = []
            if let n = Self.number(d["coreaudio_device_input"]), n > 0 { parts.append(L("输入 \(n) 声道")) }
            if let n = Self.number(d["coreaudio_device_output"]), n > 0 { parts.append(L("输出 \(n) 声道")) }
            if let rate = Self.number(d["coreaudio_device_srate"]), rate > 0 { parts.append(Self.sampleRate(rate)) }
            if let t = Self.text(d["coreaudio_device_transport"]) { parts.append(Self.audioTransport(t)) }
            if Self.flag(d["coreaudio_default_audio_input_device"]) == true { parts.append(L("默认输入")) }
            if Self.flag(d["coreaudio_default_audio_output_device"]) == true { parts.append(L("默认输出")) }
            section.items.append(.named("audio.device\(index)", name, parts.isEmpty ? "—" : parts.joined(separator: " · ")))
        }
        return section.isEmpty ? nil : section
    }

    /// 48000 → “48 kHz”，44100 → “44.1 kHz”
    static func sampleRate(_ hertz: Int64) -> String {
        let k = Double(hertz) / 1000
        return k == k.rounded() ? "\(Int(k)) kHz" : String(format: "%.1f kHz", k)
    }

    static func audioTransport(_ token: String) -> String {
        switch strip(token, "coreaudio_device_type_").lowercased() {
        case "builtin": return L("内建")
        case "usb": return "USB"
        case "hdmi": return "HDMI"
        case "displayport": return "DisplayPort"
        case "bluetooth", "bluetooth_le": return L("蓝牙")
        case "virtual": return L("虚拟设备")
        case "aggregate": return L("聚合设备")
        case "airplay": return L("隔空播放")
        case "thunderbolt": return L("雷雳")
        case "firewire": return "FireWire"
        case "pci": return "PCI"
        case "avb": return "AVB"
        case "continuity_capture", "continuitycapture": return L("连续互通")
        case let other: return other
        }
    }

    public func camera() -> SysInfoSection? {
        var section = SysInfoSection(.camera)
        for (index, c) in list("SPCameraDataType").enumerated() {
            guard let name = Self.text(c["_name"]) else { continue }
            let model = Self.text(c["spcamera_model-id"])
            section.items.append(.named("camera.device\(index)", name, model.flatMap { $0 == name ? nil : $0 } ?? L("已连接")))
        }
        return section.isEmpty ? nil : section
    }

    // MARK: 安全

    public func securityItems() -> [SysInfoItem] {
        var items: [SysInfoItem] = []
        if let sip = Self.text(list("SPSoftwareDataType").first?["system_integrity"]) {
            switch sip {
            case "integrity_enabled": items.append(SysInfoItem("security.sip", L("系统完整性保护（SIP）"), L("已启用"), tone: .good))
            case "integrity_disabled": items.append(SysInfoItem("security.sip", L("系统完整性保护（SIP）"), L("已关闭"), tone: .warn))
            default: items.append(SysInfoItem("security.sip", L("系统完整性保护（SIP）"), sip))
            }
        }
        if let bridge = list("SPiBridgeDataType").first {
            if let level = Self.text(bridge["ibridge_secure_boot"]) {
                switch level.lowercased() {
                case "full security": items.append(SysInfoItem("security.secureBoot", L("安全启动"), L("完整安全性"), tone: .good))
                case "reduced security", "medium security":
                    items.append(SysInfoItem("security.secureBoot", L("安全启动"), L("降低安全性"), tone: .warn))
                case "permissive security", "no security":
                    items.append(SysInfoItem("security.secureBoot", L("安全启动"), L("宽松安全性"), tone: .warn))
                default: items.append(SysInfoItem("security.secureBoot", L("安全启动"), level))
                }
            }
            if let ssv = Self.flag(bridge["ibridge_sb_ssv"]) {
                items.append(SysInfoItem("security.ssv", L("签名的系统卷宗"), ssv ? L("已启用") : L("已关闭"), tone: ssv ? .good : .warn))
            }
        }
        if let on = fileVault {
            items.append(SysInfoItem("security.fileVault", L("文件保险箱"), SysInfoText.onOff(on), tone: on ? .good : .warn))
        }
        if let on = gatekeeper {
            items.append(SysInfoItem("security.gatekeeper", L("门禁（Gatekeeper）"), on ? L("已启用") : L("已关闭"), tone: on ? .good : .warn))
        }
        if let firewall = list("SPFirewallDataType").first {
            if let state = Self.text(firewall["spfirewall_globalstate"]) {
                switch state {
                case "spfirewall_globalstate_allow_all":
                    items.append(SysInfoItem("security.firewall", L("防火墙"), L("已关闭")))
                case "spfirewall_globalstate_limit_connections":
                    items.append(SysInfoItem("security.firewall", L("防火墙"), L("已打开"), tone: .good))
                case "spfirewall_globalstate_block_all":
                    items.append(SysInfoItem("security.firewall", L("防火墙"), L("已打开（阻止所有传入连接）"), tone: .good))
                default:
                    items.append(SysInfoItem("security.firewall", L("防火墙"), Self.strip(state, "spfirewall_globalstate_")))
                }
                if state != "spfirewall_globalstate_allow_all", let stealth = Self.flag(firewall["spfirewall_stealthenabled"]) {
                    items.append(SysInfoItem("security.stealth", L("隐身模式"), SysInfoText.onOff(stealth)))
                }
            }
        }
        if let lock = Self.text(list("SPHardwareDataType").first?["activation_lock_status"]) {
            switch lock {
            case "activation_lock_enabled": items.append(SysInfoItem("security.activationLock", L("激活锁"), L("已打开"), tone: .good))
            case "activation_lock_disabled": items.append(SysInfoItem("security.activationLock", L("激活锁"), L("已关闭")))
            default: items.append(SysInfoItem("security.activationLock", L("激活锁"), Self.strip(lock, "activation_lock_")))
            }
        }
        return items
    }
}
