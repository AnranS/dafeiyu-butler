import CoreGraphics
import Foundation
import PomeloCore

// 新增的命令（显示器亮度、开发环境……）。main.swift 先交给这里处理，不认识的命令再走原来的分支。

enum ExtraCommands {
    static let usage = """

      display                显示器列表：调节方式、亮度、对比度
      brightness [值] [显示器]  查看 / 设置亮度：60 设为 60%，+10 / -10 相对调节；显示器可写名字的一部分或编号（默认全部）
    """

    /// 处理了返回 true
    static func handle(_ cmd: String, _ args: [String], json: Bool) -> Bool {
        switch cmd {
        case "display", "displays":
            display(json: json)
        case "brightness":
            brightness(args: Array(args.dropFirst(2)), json: json)
        default:
            return false
        }
        return true
    }

    // MARK: 显示器

    struct DisplayJSON: Encodable {
        struct Item: Encodable {
            let id: UInt32
            let name: String
            let main: Bool
            let builtin: Bool
            let resolution: String
            let method: String
            let brightness: Int?
            let contrast: Int?
        }
        let schema = JSONOut.schema
        let ddcAvailable: Bool
        let displays: [Item]
    }

    static func displayItems(_ service: DisplayBrightnessService) -> [DisplayJSON.Item] {
        service.currentDevices.map { d in
            DisplayJSON.Item(id: d.id, name: d.name, main: d.isMain, builtin: d.isBuiltin, resolution: d.resolutionText,
                             method: d.method.rawValue,
                             brightness: service.brightness(of: d.id).map { Int(($0 * 100).rounded()) },
                             contrast: d.supportsContrast ? service.contrast(of: d.id).map { Int(($0 * 100).rounded()) } : nil)
        }
    }

    static func display(json: Bool) {
        let service = DisplayBrightnessService.shared
        service.refresh()
        let items = displayItems(service)
        if json {
            JSONOut.emit(DisplayJSON(ddcAvailable: DisplayBrightnessService.ddcAvailable, displays: items))
            return
        }
        for d in items {
            let b = d.brightness.map { "\($0)%" } ?? "读不到"
            let c = d.contrast.map { "  对比度 \($0)%" } ?? ""
            print("\(d.main ? "*" : " ") [\(d.id)] \(pad(d.name, 14)) \(pad(BrightnessMethod(rawValue: d.method)?.title ?? d.method, 10)) 亮度 \(b)\(c)  \(d.resolution)")
        }
    }

    static func brightness(args: [String], json: Bool) {
        let service = DisplayBrightnessService.shared
        let devices = service.refresh()
        guard let value = args.first else {
            display(json: json)
            return
        }
        let relative = value.hasPrefix("+") || value.hasPrefix("-")
        guard let number = Double(value) else {
            if json { JSONOut.fail("亮度要写 0–100 的数字，或 +10 / -10") }
            print("亮度要写 0–100 的数字，或 +10 / -10")
            exit(1)
        }
        var targets = devices
        if args.count > 1 {
            let key = args[1].lowercased()
            targets = devices.filter { String($0.id) == key || $0.name.lowercased().contains(key) }
            guard !targets.isEmpty else {
                if json { JSONOut.fail("没有找到显示器：\(args[1])") }
                print("没有找到显示器：\(args[1])")
                exit(1)
            }
        }
        for d in targets {
            let current = service.brightness(of: d.id) ?? 0.5
            let target = min(100, max(0, relative ? current * 100 + number : number)) / 100
            let after = service.setBrightnessAndWait(target, of: d.id)
            if !json {
                print("\(d.name)：\(Int((current * 100).rounded()))% → \(after.map { "\(Int(($0 * 100).rounded()))%" } ?? "读不到")")
            }
        }
        if json { JSONOut.emit(DisplayJSON(ddcAvailable: DisplayBrightnessService.ddcAvailable, displays: displayItems(service))) }
    }
}
