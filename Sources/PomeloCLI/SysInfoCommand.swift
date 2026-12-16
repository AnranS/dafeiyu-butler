import Foundation
import PomeloCore

// `dafeiyu sysinfo`：本机信息（和 App 里“本机信息”页是同一份）。只读。

enum SysInfoCommand {
    static let usage = L("""
      sysinfo [--reveal] [--quick] [分类…]
                             本机信息：硬件、系统、处理器、内存、显卡和显示器、存储、网络、电池、安全状态、蓝牙、USB、雷雳、音频、摄像头。
                             序列号、网卡地址、IP、电脑名这些标识默认打码，--reveal 才显示；--quick 只要马上读得到的那部分；
                             分类写英文名只看那几类：hardware software processor memory graphics storage network power security
                             bluetooth usb thunderbolt audio camera
    """)

    struct ItemJSON: Encodable {
        let key: String
        let label: String
        /// 打着码的标识是 null
        let value: String?
        let sensitive: Bool
        let status: String?
    }

    struct BlockJSON: Encodable {
        let id: String
        let title: String
        let badge: String?
        let items: [ItemJSON]
    }

    struct SectionJSON: Encodable {
        let id: String
        let title: String
        let items: [ItemJSON]
        let blocks: [BlockJSON]
    }

    struct OverviewJSON: Encodable {
        let modelName: String
        let modelIdentifier: String
        let chip: String
        let memoryBytes: Int64
        let storageBytes: Int64
        let osVersion: String
        let osBuild: String
        let bootTime: Date?
        let serial: String?
    }

    struct ReportJSON: Encodable {
        let schema = JSONOut.schema
        let generatedAt: Date
        /// false：只有马上读得到的那部分（--quick）
        let complete: Bool
        /// 标识信息是不是原样给出来了（--reveal）
        let revealed: Bool
        let overview: OverviewJSON
        let sections: [SectionJSON]
    }

    static func run(_ args: [String], json: Bool) {
        let reveal = args.contains("--reveal")
        let quick = args.contains("--quick")
        let wanted = args.filter { !$0.hasPrefix("--") }.map { $0.lowercased() }
        let unknown = wanted.filter { SysInfoSection.Kind(rawValue: $0) == nil }
        if !unknown.isEmpty {
            let message = L("没有这个分类：\(unknown.joined(separator: " "))。可以写：\(SysInfoSection.Kind.allCases.map(\.rawValue).joined(separator: " "))")
            if json { JSONOut.fail(message) }
            print(message)
            exit(1)
        }
        let report = quick ? SysInfo.quick() : SysInfo.full()
        let sections = wanted.isEmpty ? report.sections : report.sections.filter { wanted.contains($0.kind.rawValue) }
        if json {
            func item(_ i: SysInfoItem) -> ItemJSON {
                ItemJSON(key: i.key, label: i.displayLabel(reveal: reveal), value: i.sensitive && !reveal ? nil : i.display(reveal: reveal),
                         sensitive: i.sensitive,
                         status: i.tone?.rawValue)
            }
            let o = report.overview
            JSONOut.emit(ReportJSON(
                generatedAt: report.generatedAt, complete: report.complete, revealed: reveal,
                overview: OverviewJSON(modelName: o.modelName, modelIdentifier: o.modelIdentifier, chip: o.chip, memoryBytes: o.memoryBytes,
                                       storageBytes: o.storageBytes, osVersion: o.osVersion, osBuild: o.osBuild, bootTime: o.bootTime,
                                       serial: reveal ? o.serial : nil),
                sections: sections.map { s in
                    SectionJSON(id: s.id, title: s.title, items: s.items.map(item),
                                blocks: s.blocks.map {
                                    BlockJSON(id: $0.id, title: $0.displayTitle(reveal: reveal), badge: $0.badge, items: $0.items.map(item))
                                })
                }))
            return
        }
        print(report.text(reveal: reveal, sections: sections))
        if !reveal, SysInfoReport.hasMask(sections) {
            print("\n" + L("序列号、网卡地址、IP、电脑名这些标识打了码；要看原值加 --reveal。"))
        }
    }
}
