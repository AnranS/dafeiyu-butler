import CoreAudio
import Foundation
import XCTest
@testable import PomeloCore

/// 控制中心（音频设备、保持唤醒、能耗）和开机自启项的纯逻辑。设备、标签都是编的
final class ControlsTests: XCTestCase {
    // MARK: 音频

    let devices = [
        AudioDevice(id: 11, uid: "builtin", name: "Test Speakers", transport: .builtIn, outputChannels: 2, isDefaultOutput: true),
        AudioDevice(id: 12, uid: "usb-dac", name: "Test DAC", transport: .usb, outputChannels: 2),
        AudioDevice(id: 13, uid: "usb-dac-2", name: "Test DAC Pro", transport: .usb, outputChannels: 2, inputChannels: 1, isDefaultInput: true),
        AudioDevice(id: 14, uid: "bt", name: "Test Buds", transport: .bluetooth, outputChannels: 2, inputChannels: 1),
    ]

    func testMatchingADeviceByName() {
        XCTAssertEqual(AudioDevices.match("test dac", in: devices)?.id, 12)           // 完全一样的优先
        XCTAssertEqual(AudioDevices.match("Test DAC P", in: devices)?.id, 13)         // 开头
        XCTAssertEqual(AudioDevices.match("buds", in: devices)?.id, 14)               // 包含
        XCTAssertEqual(AudioDevices.match("14", in: devices)?.id, 14)                 // 编号
        XCTAssertEqual(AudioDevices.match("builtin", in: devices)?.id, 11)            // 固定标识
        XCTAssertNil(AudioDevices.match("test", in: devices))                         // 好几个都对得上：不猜
        XCTAssertNil(AudioDevices.match("nothing", in: devices))
        XCTAssertNil(AudioDevices.match("  ", in: devices))
    }

    func testVolumeTargets() {
        XCTAssertEqual(AudioDevices.targetVolume("60", current: 0.2), 0.6)
        XCTAssertEqual(AudioDevices.targetVolume("60%", current: 0.2), 0.6)
        XCTAssertEqual(AudioDevices.targetVolume("+10", current: 0.25) ?? 0, 0.35, accuracy: 0.0001)
        XCTAssertEqual(AudioDevices.targetVolume("-10", current: 0.05), 0)
        XCTAssertEqual(AudioDevices.targetVolume("250", current: 0.5), 1)
        XCTAssertNil(AudioDevices.targetVolume("loud", current: 0.5))
        XCTAssertNil(AudioDevices.targetVolume("nan", current: 0.5))
    }

    func testAudioStateAndSymbols() {
        let state = AudioState(devices: devices, outputVolume: 0.4)
        XCTAssertEqual(state.outputs.map(\.id), [11, 12, 13, 14])
        XCTAssertEqual(state.inputs.map(\.id), [13, 14])
        XCTAssertEqual(state.defaultOutput?.id, 11)
        XCTAssertEqual(state.defaultInput?.id, 13)
        XCTAssertEqual(devices[0].symbol(input: false), "speaker.wave.2")
        XCTAssertEqual(devices[1].symbol(input: false), "hifispeaker")
        XCTAssertEqual(devices[3].symbol(input: true), "mic")
        XCTAssertEqual(AudioDevice(id: 1, uid: "a", name: "Sam’s AirPods Pro", transport: .bluetooth, outputChannels: 2).symbol(input: false), "airpodspro")
        XCTAssertEqual(AudioDevice.Transport(code: kAudioDeviceTransportTypeUSB), .usb)
        XCTAssertEqual(AudioDevice.Transport(code: kAudioDeviceTransportTypeBuiltIn), .builtIn)
        XCTAssertEqual(AudioDevice.Transport(code: kAudioDeviceTransportTypeBluetoothLE), .bluetooth)
        XCTAssertEqual(AudioDevice.Transport(code: 1), .other)
    }

    /// 在跑测试的这台机器上真读一遍：只看形状，不改任何设置
    func testReadingAudioOnThisMachine() {
        let state = AudioState.read()
        XCTAssertLessThanOrEqual(state.devices.filter(\.isDefaultOutput).count, 1)
        XCTAssertLessThanOrEqual(state.devices.filter(\.isDefaultInput).count, 1)
        for d in state.devices {
            XCTAssertFalse(d.name.isEmpty)
            XCTAssertTrue(d.hasOutput || d.hasInput)
        }
        if let v = state.outputVolume { XCTAssertTrue((0...1).contains(v)) }
    }

    // MARK: 保持唤醒

    func testKeepAwakeText() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(KeepAwake.remainingText(until: now.addingTimeInterval(750), now: now), "12:30")
        XCTAssertEqual(KeepAwake.remainingText(until: now.addingTimeInterval(3909), now: now), "1:05:09")
        XCTAssertEqual(KeepAwake.remainingText(until: now.addingTimeInterval(-5), now: now), "0:00")
        XCTAssertEqual(KeepAwake.durationTitle(nil), "一直开着")
        XCTAssertEqual(KeepAwake.durationTitle(30), "30 分钟")
        XCTAssertEqual(KeepAwake.durationTitle(120), "2 小时")
        XCTAssertEqual(KeepAwake.durations.first ?? 1, nil)
    }

    /// 真的向系统登记一个“别睡”的声明，再释放（几毫秒，不影响别的）
    func testKeepAwakeAssertionLifecycle() throws {
        let assertion = try XCTUnwrap(KeepAwakeAssertion(mode: .system, reason: "Dafeiyu unit test"))
        XCTAssertTrue(assertion.isActive)
        assertion.release()
        XCTAssertFalse(assertion.isActive)
        assertion.release()   // 重复释放没事
    }

    // MARK: 能耗

    func testEnergyRanking() {
        let processes = [
            ProcessStat(pid: 1, name: "Browser", appPath: "/Applications/Browser.app", cpu: 20, memory: 1, power: 1.5),
            // Helper 嵌在浏览器里：算到浏览器头上
            ProcessStat(pid: 2, name: "Browser Helper", appPath: "/Applications/Browser.app/Contents/Frameworks/Helper.app", cpu: 30, memory: 1, power: 2.0),
            ProcessStat(pid: 3, name: "node", appPath: nil, cpu: 50, memory: 1, power: 0.8),
            ProcessStat(pid: 4, name: "node", appPath: nil, cpu: 10, memory: 1, power: 0.4),
            ProcessStat(pid: 5, name: "idle", appPath: nil, cpu: 0, memory: 1, power: 0.01),
            ProcessStat(pid: 6, name: "fresh", appPath: nil, cpu: 5, memory: 1),
        ]
        let ranked = AppEnergy.rank(processes)
        XCTAssertEqual(ranked.map(\.name), ["Browser", "node"])
        XCTAssertEqual(ranked[0].power, 3.5, accuracy: 0.0001)
        XCTAssertEqual(ranked[0].cpu, 50, accuracy: 0.0001)
        XCTAssertEqual(ranked[0].appPath, "/Applications/Browser.app")
        XCTAssertEqual(ranked[1].power, 1.2, accuracy: 0.0001)
        XCTAssertEqual(AppEnergy.rank(processes, limit: 1).count, 1)
        XCTAssertTrue(AppEnergy.rank([]).isEmpty)
        XCTAssertTrue(SMCReader.plausiblePower(12.5))
        XCTAssertFalse(SMCReader.plausiblePower(0))        // 台式机上这个传感器读出来是 0：当作没有
        XCTAssertFalse(SMCReader.plausiblePower(-3))
        XCTAssertFalse(SMCReader.plausiblePower(.nan))
        XCTAssertFalse(SMCReader.plausiblePower(5000))
    }

    // MARK: 开机自启项

    func testParsingLaunchctlOutput() {
        let disabled = StartupItems.parseDisabled("""
        disabled services = {
        \t\t"com.example.one" => disabled
        \t\t"com.example.two" => enabled
        \t\t"com.example.old" => true
        \t\t"com.example.old2" => false
        \t\tgarbage line
        }
        """)
        XCTAssertEqual(disabled, ["com.example.one": true, "com.example.two": false, "com.example.old": true, "com.example.old2": false])
        let running = StartupItems.parseList("PID\tStatus\tLabel\n512\t0\tcom.example.one\n-\t78\tcom.example.two\nbad line\n")
        XCTAssertEqual(running["com.example.one"] ?? nil, 512)
        XCTAssertEqual(running.keys.sorted(), ["com.example.one", "com.example.two"])
        XCTAssertNil(running["com.example.two"] ?? nil)
    }

    func testItemsFromLaunchdPlists() {
        let running: [String: Int32?] = ["com.example.sync": 77, "com.example.idle": nil]
        let sync = StartupItems.item(kind: .userAgent, plistPath: "/Users/tester/Library/LaunchAgents/com.example.sync.plist",
                                     dict: ["Label": "com.example.sync", "ProgramArguments": ["/Applications/Example Sync.app/Contents/MacOS/agent", "--bg"],
                                            "RunAtLoad": true, "KeepAlive": ["SuccessfulExit": false]],
                                     disabled: [:], running: running)
        XCTAssertEqual(sync.name, "Example Sync")
        XCTAssertEqual(sync.appPath, "/Applications/Example Sync.app")
        XCTAssertEqual(sync.program, "/Applications/Example Sync.app/Contents/MacOS/agent --bg")
        XCTAssertEqual([sync.enabled, sync.running == true, sync.runAtLoad, sync.keepAlive, sync.startsAutomatically], [true, true, true, true, true])
        XCTAssertEqual(sync.trigger, "登录后一直保持运行")
        // 没写标签的用文件名；脚本解释器不当名字；launchctl 记下来的停用优先于 plist 里的默认值
        let script = StartupItems.item(kind: .userAgent, plistPath: "/Users/tester/Library/LaunchAgents/com.example.idle.plist",
                                       dict: ["ProgramArguments": ["/bin/sh", "-c", "echo hi"], "Disabled": false],
                                       disabled: ["com.example.idle": true], running: running)
        XCTAssertEqual(script.label, "com.example.idle")
        XCTAssertEqual(script.name, "com.example.idle")
        XCTAssertEqual([script.enabled, script.running == false, script.startsAutomatically], [false, true, false])
        XCTAssertEqual(script.trigger, "需要时才运行")
        // plist 里写着 Disabled、launchctl 没记过的：按 plist
        XCTAssertFalse(StartupItems.item(kind: .userAgent, plistPath: "/x/a.plist", dict: ["Label": "a", "Disabled": true], disabled: [:], running: [:]).enabled)
        // 系统服务：看不到进程；安全软件 / VPN 标成受保护
        let daemon = StartupItems.item(kind: .globalDaemon, plistPath: "/Library/LaunchDaemons/com.example.wireguard.plist",
                                       dict: ["Label": "com.example.wireguard", "Program": "/usr/local/bin/wg-helper", "RunAtLoad": true],
                                       disabled: [:], running: nil)
        XCTAssertNil(daemon.running)
        XCTAssertTrue(daemon.isProtected)
        XCTAssertEqual(daemon.name, "wg-helper")
        XCTAssertEqual(daemon.trigger, "开机时运行")
        XCTAssertEqual(StartupItems.sorted([daemon, script, sync]).map(\.label), ["com.example.idle", "com.example.sync", "com.example.wireguard"])
        XCTAssertEqual(sync.id, "userAgent:com.example.sync")
    }

    func testToggleCommandsOnlyForUserAgents() {
        let agent = StartupItem(kind: .userAgent, name: "Sync", label: "com.example.sync", path: "/Users/tester/Library/LaunchAgents/com.example.sync.plist")
        XCTAssertEqual(StartupItems.toggleCommands(agent, enable: false, uid: 501),
                       [["/bin/launchctl", "disable", "gui/501/com.example.sync"], ["/bin/launchctl", "bootout", "gui/501/com.example.sync"]])
        XCTAssertEqual(StartupItems.toggleCommands(agent, enable: true, uid: 501),
                       [["/bin/launchctl", "enable", "gui/501/com.example.sync"],
                        ["/bin/launchctl", "bootstrap", "gui/501", "/Users/tester/Library/LaunchAgents/com.example.sync.plist"]])
        // 所有用户的、系统服务、登录项：不出命令（要管理员权限 / 走别的路）
        for kind in [StartupItem.Kind.globalAgent, .globalDaemon, .loginItem] {
            XCTAssertTrue(StartupItems.toggleCommands(StartupItem(kind: kind, name: "x", label: "x", path: "/x"), enable: false).isEmpty)
            XCTAssertNotNil(StartupItems.setEnabled(StartupItem(kind: kind, name: "x", label: "x", path: "/x"), false))
        }
        XCTAssertTrue(StartupItem.Kind.userAgent.isEditable)
        XCTAssertFalse(StartupItem.Kind.globalDaemon.isEditable)
    }

    func testLoginItems() {
        let items = StartupItems.parseLoginItems("Example\t/Applications/Example.app\tfalse\nHidden One\t/Applications/Hidden One.app\ttrue\nNo Path\t\tfalse\n\n")
        XCTAssertEqual(items.map(\.name), ["Example", "Hidden One", "No Path"])
        XCTAssertEqual(items.map(\.hidden), [false, true, false])
        XCTAssertEqual(items[0].appPath, "/Applications/Example.app")
        XCTAssertNil(items[2].appPath)
        XCTAssertEqual(items[1].trigger, "登录时打开（隐藏）")
        XCTAssertTrue(items.allSatisfy { $0.kind == .loginItem && $0.startsAutomatically })
        // 名字、路径里的引号和反斜杠转义，不会把脚本截断
        XCTAssertEqual(StartupItems.appleScriptString(#"a"b\c"#), #""a\"b\\c""#)
        XCTAssertEqual(StartupItems.removeLoginItemScript(name: #"Evil" & do shell script "x"#),
                       #"tell application "System Events" to delete (every login item whose name is "Evil\" & do shell script \"x")"#)
        XCTAssertEqual(StartupItems.addLoginItemScript(path: "/Applications/Example.app", hidden: true),
                       #"tell application "System Events" to make login item at end with properties {path:"/Applications/Example.app", hidden:true}"#)
    }

    /// 这台机器上真扫一遍后台项目（只读）：不崩，每一项都有标签和路径
    func testScanningThisMachine() {
        let items = StartupItems.scanLaunchItems()
        for i in items {
            XCTAssertFalse(i.label.isEmpty)
            XCTAssertTrue(i.path.hasSuffix(".plist"))
            XCTAssertNotEqual(i.kind, .loginItem)
        }
        XCTAssertEqual(Set(items.map(\.id)).count, items.count)
    }
}
