import Foundation
import PomeloCore

// `dafeiyu audio`：音频设备（和 App 里“控制中心”页是同一套）。不带参数只看；带参数才改，改的是系统自己的声音设置。

enum AudioCommand {
    static let usage = L("""
      audio                  音频设备：输出 / 输入设备列表、默认设备、音量和静音
      audio output|input <设备>   把默认输出 / 输入换成这个设备（写名字的一部分或列表里的编号）
      audio volume [值]      查看 / 设置输出音量：60 设为 60%，+10 / -10 相对调节
      audio mute|mic [on|off|toggle]   输出静音 / 麦克风静音
    """)

    struct DeviceJSON: Encodable {
        let id: UInt32
        let uid: String
        let name: String
        let transport: String
        let outputChannels: Int
        let inputChannels: Int
        let isDefaultOutput: Bool
        let isDefaultInput: Bool
    }

    struct StateJSON: Encodable {
        let schema = JSONOut.schema
        let devices: [DeviceJSON]
        /// 0–100；设备没有音量控制时没有这个字段
        let outputVolume: Int?
        let inputVolume: Int?
        let outputMuted: Bool?
        let inputMuted: Bool?
    }

    static func percent(_ v: Float?) -> Int? { v.map { Int(($0 * 100).rounded()) } }

    static func fail(_ message: String, json: Bool) -> Never {
        if json { JSONOut.fail(message) }
        FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
        exit(1)
    }

    static func run(_ args: [String], json: Bool) {
        let args = args.filter { $0 != "--json" }
        switch args.first?.lowercased() {
        case nil, "list":
            break
        case "output", "input":
            let input = args[0].lowercased() == "input"
            let query = args.dropFirst().joined(separator: " ")
            let candidates = AudioDevices.all().filter { input ? $0.hasInput : $0.hasOutput }
            guard !query.isEmpty else { fail(L("要写设备的名字（或列表里的编号）"), json: json) }
            guard let device = AudioDevices.match(query, in: candidates) else {
                fail(L("没有找到叫“\(query)”的设备，或者有好几个都对得上；先用 dafeiyu audio 看看列表"), json: json)
            }
            guard AudioDevices.setDefault(device.id, input: input) else { fail(L("没能切换到“\(device.name)”"), json: json) }
        case "volume":
            guard let device = AudioDevices.defaultDevice(input: false) else { fail(L("没有输出设备"), json: json) }
            if let text = args.dropFirst().first {
                guard let current = AudioDevices.volume(device, input: false) else { fail(L("这个输出设备不能调音量"), json: json) }
                guard let target = AudioDevices.targetVolume(text, current: current) else {
                    fail(L("音量写 0–100 的数字，或者 +10 / -10"), json: json)
                }
                guard AudioDevices.setVolume(target, device: device, input: false) else {
                    fail(L("这个输出设备不能调音量"), json: json)
                }
            }
        case "mute", "mic":
            let input = args[0].lowercased() == "mic"
            guard let device = AudioDevices.defaultDevice(input: input) else {
                fail(input ? L("没有输入设备") : L("没有输出设备"), json: json)
            }
            guard let current = AudioDevices.isMuted(device, input: input) else { fail(L("这个设备不支持静音"), json: json) }
            let target: Bool
            switch args.dropFirst().first?.lowercased() {
            case nil, "toggle": target = !current
            case "on", "1", "true": target = true
            case "off", "0", "false": target = false
            default: fail(L("写 on、off 或 toggle"), json: json)
            }
            guard AudioDevices.setMuted(target, device: device, input: input) else { fail(L("这个设备不支持静音"), json: json) }
        default:
            fail(L("不认识的子命令：\(args[0])") + "\n" + usage, json: json)
        }
        show(json: json)
    }

    static func show(json: Bool) {
        let state = AudioState.read()
        if json {
            JSONOut.emit(StateJSON(
                devices: state.devices.map {
                    DeviceJSON(id: $0.id, uid: $0.uid, name: $0.name, transport: $0.transport.rawValue, outputChannels: $0.outputChannels,
                               inputChannels: $0.inputChannels, isDefaultOutput: $0.isDefaultOutput, isDefaultInput: $0.isDefaultInput)
                },
                outputVolume: percent(state.outputVolume), inputVolume: percent(state.inputVolume),
                outputMuted: state.outputMuted, inputMuted: state.inputMuted))
            return
        }
        func section(_ title: String, _ devices: [AudioDevice], input: Bool, volume: Float?, muted: Bool?) {
            var head = "== \(title)"
            if let v = percent(volume) { head += "  " + L("音量 \(v)%") }
            if muted == true { head += "  " + L("已静音") }
            print(head)
            if devices.isEmpty { print("  " + L("没有设备")) }
            for d in devices {
                let isDefault = input ? d.isDefaultInput : d.isDefaultOutput
                let channels = input ? d.inputChannels : d.outputChannels
                let detail = [d.transport.title, L("\(channels) 声道")].filter { !$0.isEmpty }.joined(separator: " · ")
                print("  \(isDefault ? "●" : "○") \(d.name)  [\(d.id)]  \(detail)")
            }
        }
        section(L("输出"), state.outputs, input: false, volume: state.outputVolume, muted: state.outputMuted)
        section(L("输入"), state.inputs, input: true, volume: state.inputVolume, muted: state.inputMuted)
    }
}
