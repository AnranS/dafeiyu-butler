import Foundation

// “本机信息”页的数据：这台电脑和系统的各种详细信息。
// 每个分类是一组“名称 / 值”，显示器、硬盘、网络接口这种有好几个的，每个是一小块。
// 界面、命令行（dafeiyu sysinfo）用的是同一份。

/// 一行：名称 + 值
public struct SysInfoItem: Sendable, Equatable, Codable, Identifiable {
    /// 安全相关的行前面那个点的颜色
    public enum Tone: String, Sendable, Codable {
        /// 开着、正常
        case good
        /// 关着、值得留意
        case warn
    }

    /// 稳定的名字（hardware.serial 这种），给 JSON 和测试用
    public var key: String
    public var label: String
    public var value: String
    /// 能认出这台电脑、这个人或所在位置的值（序列号、UUID、网卡地址、IP、电脑名、用户名、Wi-Fi 名称）：默认打码
    public var sensitive: Bool
    public var tone: Tone?
    /// 名称是设备、卷宗的名字、里面带着人名（“某某的 AirPods”）时，打码状态下显示的名称（“••••的 AirPods”）；nil：名称不用打码
    public var maskedLabel: String?
    /// 值里带着人名时，打码状态下显示的值（“/Volumes/••••的硬盘”）；sensitive 的整个值都打码，用不着这个
    public var maskedValue: String?

    public var id: String { key }

    public init(_ key: String, _ label: String, _ value: String, sensitive: Bool = false, tone: Tone? = nil) {
        self.key = key
        self.label = label
        self.value = value
        self.sensitive = sensitive
        self.tone = tone
    }

    /// 名称是设备 / 卷宗 / 接口的名字的一行：名字里“某某的”那一段默认打码
    public static func named(_ key: String, _ name: String, _ value: String, sensitive: Bool = false, tone: Tone? = nil) -> SysInfoItem {
        var item = SysInfoItem(key, name, value, sensitive: sensitive, tone: tone)
        item.maskedLabel = SysInfoPrivacy.ownerMasked(name)
        return item
    }

    /// 界面上显示的值：没点“显示”时标识信息整个打码（固定长度，不透露原来有多长），值里的人名换成圆点
    public func display(reveal: Bool) -> String {
        if reveal { return value }
        return sensitive ? SysInfoItem.mask : (maskedValue ?? value)
    }

    /// 界面上显示的名称：没点“显示”时名字里的人名换成圆点
    public func displayLabel(reveal: Bool) -> String { reveal ? label : (maskedLabel ?? label) }

    /// 这一行有没有打着码的东西（整个值，或者名称 / 值里的人名）
    public var hasMask: Bool { sensitive || maskedLabel != nil || maskedValue != nil }

    public static let mask = "••••••••"
}

/// 一小块：一台显示器、一块硬盘、一个网络接口、一个蓝牙设备
public struct SysInfoBlock: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var title: String
    /// 标题后面的小标签：“主显示器”“已连接”“启动盘”
    public var badge: String?
    public var items: [SysInfoItem]
    /// 标题是设备、卷宗的名字、里面带着人名时，打码状态下显示的标题；nil：标题不用打码
    public var maskedTitle: String?

    public init(id: String, title: String, badge: String? = nil, items: [SysInfoItem]) {
        self.id = id
        self.title = title
        self.badge = badge
        self.items = items
    }

    /// 标题是设备 / 卷宗 / 接口的名字的一块：名字里“某某的”那一段默认打码
    public static func named(id: String, name: String, badge: String? = nil, items: [SysInfoItem]) -> SysInfoBlock {
        var block = SysInfoBlock(id: id, title: name, badge: badge, items: items)
        block.maskedTitle = SysInfoPrivacy.ownerMasked(name)
        return block
    }

    public func displayTitle(reveal: Bool) -> String { reveal ? title : (maskedTitle ?? title) }
}

/// 一个分类（一张卡片）
public struct SysInfoSection: Sendable, Equatable, Codable, Identifiable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        case hardware, software, processor, memory, graphics, storage, network, power, security, bluetooth, usb, thunderbolt, audio, camera

        public var title: String {
            switch self {
            case .hardware: return L("硬件")
            case .software: return L("系统")
            case .processor: return L("处理器")
            case .memory: return L("内存")
            case .graphics: return L("图形与显示器")
            case .storage: return L("存储")
            case .network: return L("网络")
            case .power: return L("电池与电源")
            case .security: return L("安全")
            case .bluetooth: return L("蓝牙")
            case .usb: return "USB"
            case .thunderbolt: return L("雷雳 / USB4")
            case .audio: return L("音频")
            case .camera: return L("摄像头")
            }
        }

        /// SF Symbol
        public var symbol: String {
            switch self {
            case .hardware: return "desktopcomputer"
            case .software: return "apple.logo"
            case .processor: return "cpu"
            case .memory: return "memorychip"
            case .graphics: return "display"
            case .storage: return "internaldrive"
            case .network: return "network"
            case .power: return "battery.75percent"
            case .security: return "lock.shield"
            case .bluetooth: return "dot.radiowaves.left.and.right"
            case .usb: return "cable.connector"
            case .thunderbolt: return "bolt"
            case .audio: return "speaker.wave.2"
            case .camera: return "web.camera"
            }
        }
    }

    public var kind: Kind
    public var items: [SysInfoItem]
    public var blocks: [SysInfoBlock]

    public var id: String { kind.rawValue }
    public var title: String { kind.title }
    public var isEmpty: Bool { items.isEmpty && blocks.isEmpty }
    /// 一共多少行
    public var rowCount: Int { items.count + blocks.reduce(0) { $0 + $1.items.count } }

    public init(_ kind: Kind, items: [SysInfoItem] = [], blocks: [SysInfoBlock] = []) {
        self.kind = kind
        self.items = items
        self.blocks = blocks
    }
}

/// 页面顶上那一块：这是台什么电脑
public struct SysInfoOverview: Sendable, Equatable, Codable {
    /// “Mac Studio (M5 Ultra)”这样的名字；读不到时是型号标识符
    public var modelName: String
    /// “Mac16,9”
    public var modelIdentifier: String
    public var chip: String
    public var memoryBytes: Int64
    /// 启动盘的容量
    public var storageBytes: Int64
    /// “macOS 27.2.1”
    public var osVersion: String
    /// “26B131”
    public var osBuild: String
    public var bootTime: Date?
    public var serial: String?
    /// 电脑的图标（SF Symbol）
    public var symbol: String

    public init(modelName: String, modelIdentifier: String, chip: String, memoryBytes: Int64, storageBytes: Int64,
                osVersion: String, osBuild: String, bootTime: Date?, serial: String?, symbol: String) {
        self.modelName = modelName
        self.modelIdentifier = modelIdentifier
        self.chip = chip
        self.memoryBytes = memoryBytes
        self.storageBytes = storageBytes
        self.osVersion = osVersion
        self.osBuild = osBuild
        self.bootTime = bootTime
        self.serial = serial
        self.symbol = symbol
    }
}

public struct SysInfoReport: Sendable, Equatable, Codable {
    public var generatedAt: Date
    public var overview: SysInfoOverview
    public var sections: [SysInfoSection]
    /// 要起子进程才读得到的那部分（固件版本、蓝牙、雷雳、音频、安全状态……）是不是已经并进来了
    public var complete: Bool

    public init(generatedAt: Date = Date(), overview: SysInfoOverview, sections: [SysInfoSection], complete: Bool) {
        self.generatedAt = generatedAt
        self.overview = overview
        self.sections = sections
        self.complete = complete
    }

    public func section(_ kind: SysInfoSection.Kind) -> SysInfoSection? { sections.first { $0.kind == kind } }

    /// 按搜索词筛：分类名、小块的标题、行的名称和值里有这个词的留下。
    /// 打着码的东西不参与（不然靠“搜不搜得到”就能一位一位试出来）
    public func filtered(_ query: String, reveal: Bool) -> [SysInfoSection] {
        filtered(query, titlesRevealed: reveal) { _ in reveal }
    }

    /// 同上；哪些行现在是看得见的由调用的人说（页面上可以单独点开某一行），小块的标题只跟着“全部显示”
    public func filtered(_ query: String, titlesRevealed: Bool = false, isRevealed: (SysInfoItem) -> Bool) -> [SysInfoSection] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return sections }
        func hit(_ s: String) -> Bool { s.lowercased().contains(q) }
        func hit(_ item: SysInfoItem) -> Bool {
            let shown = isRevealed(item)
            return hit(item.displayLabel(reveal: shown)) || ((shown || !item.sensitive) && hit(item.display(reveal: shown)))
        }
        return sections.compactMap { section in
            if hit(section.title) { return section }
            var out = section
            out.items = section.items.filter(hit)
            out.blocks = section.blocks.compactMap { block in
                if hit(block.displayTitle(reveal: titlesRevealed)) || (block.badge.map(hit) ?? false) { return block }
                var b = block
                b.items = block.items.filter(hit)
                return b.items.isEmpty ? nil : b
            }
            return out.isEmpty ? nil : out
        }
    }

    /// 整份报告的纯文本（“复制报告”、命令行）。reveal 为 false 时标识信息打码
    public func text(reveal: Bool, sections only: [SysInfoSection]? = nil) -> String {
        text(titlesRevealed: reveal, sections: only) { _ in reveal }
    }

    /// 同上；哪些行现在是看得见的由调用的人说：页面上“复制报告”出来的和页面上看到的一样
    public func text(titlesRevealed: Bool, sections only: [SysInfoSection]? = nil, isRevealed: (SysInfoItem) -> Bool) -> String {
        var lines: [String] = []
        let o = overview
        lines.append("\(o.modelName) · \(o.chip) · \(ByteFormat.memory(o.memoryBytes)) · \(o.osVersion) (\(o.osBuild))")
        func line(_ item: SysInfoItem) -> String {
            let shown = isRevealed(item)
            return "\(item.displayLabel(reveal: shown)): \(item.display(reveal: shown))"
        }
        for section in only ?? sections where !section.isEmpty {
            lines.append("")
            lines.append("== \(section.title)")
            for item in section.items { lines.append(line(item)) }
            for block in section.blocks {
                lines.append("-- \(block.displayTitle(reveal: titlesRevealed))\(block.badge.map { L("（\($0)）") } ?? "")")
                for item in block.items { lines.append("   " + line(item)) }
            }
        }
        return lines.joined(separator: "\n")
    }

    /// 有没有打着码的东西（命令行据此提示“加 --reveal 看原值”）
    public static func hasMask(_ sections: [SysInfoSection]) -> Bool {
        sections.contains { s in
            s.items.contains(where: \.hasMask) || s.blocks.contains { $0.maskedTitle != nil || $0.items.contains(where: \.hasMask) }
        }
    }
}

public extension ByteFormat {
    /// 内存按 1024 进制说（“96 GB”，不是“103 GB”），和“关于本机”一致
    static func memory(_ bytes: Int64) -> String {
        let gb = Double(max(0, bytes)) / 1_073_741_824
        if gb >= 1 { return gb == gb.rounded() ? "\(Int(gb)) GB" : String(format: "%.1f GB", gb) }
        return "\(Int((Double(max(0, bytes)) / 1_048_576).rounded())) MB"
    }

    /// 缓存大小这种小的、按 1024 进制的数：“192 KB”“16 MB”
    static func binary(_ bytes: Int64) -> String {
        let b = Double(max(0, bytes))
        if b < 1024 { return "\(Int(b)) B" }
        var value = b / 1024
        var index = 0
        let units = ["KB", "MB", "GB", "TB"]
        while value >= 1024 && index < units.count - 1 {
            value /= 1024
            index += 1
        }
        return value == value.rounded() ? "\(Int(value)) \(units[index])" : String(format: "%.1f \(units[index])", value)
    }
}

/// 本机信息里用到的几种写法
public enum SysInfoText {
    /// 已经运行了多久：“3 天 4 小时”“5 小时 12 分钟”“8 分钟”
    public static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let days = total / 86400, hours = total % 86400 / 3600, minutes = total % 3600 / 60
        if days > 0 { return L("\(days) 天 \(hours) 小时") }
        if hours > 0 { return L("\(hours) 小时 \(minutes) 分钟") }
        return L("\(minutes) 分钟")
    }

    public static func yesNo(_ flag: Bool) -> String { flag ? L("是") : L("否") }
    public static func onOff(_ flag: Bool) -> String { flag ? L("已打开") : L("已关闭") }

    /// 刷新率：整数就不带小数（“60 Hz”“59.94 Hz”）
    public static func hertz(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        return rounded == rounded.rounded() ? "\(Int(rounded)) Hz" : String(format: "%.2f Hz", rounded)
    }

    /// 网速、接口速率：按 1000 进制（“1 Gb/s”“480 Mb/s”“2.5 Gb/s”）
    public static func bitRate(_ bitsPerSecond: Double) -> String {
        func trim(_ v: Double) -> String { v == v.rounded() ? "\(Int(v))" : String(format: "%.1f", v) }
        if bitsPerSecond >= 1_000_000_000 { return "\(trim(bitsPerSecond / 1_000_000_000)) Gb/s" }
        if bitsPerSecond >= 1_000_000 { return "\(trim(bitsPerSecond / 1_000_000)) Mb/s" }
        return "\(trim(bitsPerSecond / 1000)) kb/s"
    }

    /// 屏幕对角线（英寸）：按物理尺寸（毫米）算。读不到尺寸（投影仪、有些电视报 0）时返回 nil
    public static func diagonalInches(widthMM: Double, heightMM: Double) -> Double? {
        guard widthMM > 10, heightMM > 10 else { return nil }
        return (widthMM * widthMM + heightMM * heightMM).squareRoot() / 25.4
    }

    /// 像素密度：对角线上的像素数 ÷ 对角线英寸
    public static func pixelsPerInch(pixelWidth: Int, pixelHeight: Int, inches: Double) -> Int? {
        guard inches > 1, pixelWidth > 0, pixelHeight > 0 else { return nil }
        let diagonal = Double(pixelWidth * pixelWidth + pixelHeight * pixelHeight).squareRoot()
        return Int((diagonal / inches).rounded())
    }

    /// 电脑的图标：按型号名字挑（读不到名字时按型号标识符）
    public static func deviceSymbol(modelName: String, modelIdentifier: String, hasBattery: Bool) -> String {
        let name = (modelName + " " + modelIdentifier).lowercased()
        if name.contains("macbook") || hasBattery { return "laptopcomputer" }
        if name.contains("mac studio") { return "macstudio" }
        if name.contains("mac mini") || name.contains("macmini") { return "macmini" }
        if name.contains("mac pro") || name.contains("macpro") { return "macpro.gen3" }
        if name.contains("imac") { return "desktopcomputer" }
        return "desktopcomputer"
    }
}
