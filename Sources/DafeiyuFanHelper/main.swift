import DafeiyuFanKit
import Foundation
import IOKit
import IOKit.pwr_mgt
import os

// 大肥鱼管家的风扇控制服务：SMAppService 登记的 launchd 守护进程，以 root 运行，只做调风扇这一件事。
// 位置：Dafeiyu.app/Contents/Library/HelperTools/DafeiyuFanHelper
// plist：Dafeiyu.app/Contents/Library/LaunchDaemons/app.pomelo.cleaner.fanhelper.plist（按需由 launchd 拉起，没有 KeepAlive）
//
// 什么时候交还给 macOS：App 要求、连接断开、10 秒没心跳、系统睡眠、收到 SIGTERM / SIGINT / SIGHUP、写入出错、
// 自己读到温度连续过高；上次异常退出留下的记号也会在启动时先交还。具体规则见 DafeiyuFanKit/FanControlSession.swift。

let log = Logger(subsystem: FanService.label, category: "helper")

/// 打不开 AppleSMC 时用：什么都做不了，也没有东西要交还
final class UnavailableHardware: FanHardware {
    func topology() throws -> FanTopology { throw FanControlError(.smcUnavailable) }
    func readFans() throws -> [FanReading] { [] }
    func applyManual(_ targets: [FanTarget], shouldAbort: () -> Bool) throws -> [FanTarget] { throw FanControlError(.smcUnavailable) }
    func restoreAuto() throws {}
    func hottestTemperature() -> Double? { nil }
}

// 1. 签名：只在启动时读一次自己的团队 ID，之后每个连接都按这份要求检查
let signing = CodeSigningInfo.current()
let clientRequirement = signing.teamID.flatMap(FanCodeRequirement.client(teamID:))
if clientRequirement == nil {
    log.error("helper is not signed with a team identity; every connection will be refused")
}

// 2. SMC 和控制逻辑
let hardware: FanHardware
do {
    hardware = SMCFanDriver(bus: try IOKitSMCBus())
} catch {
    log.error("AppleSMC unavailable")
    hardware = UnavailableHardware()
}
let session = FanControlSession(hardware: hardware, journal: FileOwnershipJournal(), now: { ProcessInfo.processInfo.systemUptime },
                                log: { message in log.notice("\(message, privacy: .public)") })
let server = FanHelperServer(session: session)
// 10 分钟没有连接、也没在控制：退出，launchd 下次有连接时再拉起
server.onIdle = {
    log.notice("idle, exiting")
    exit(0)
}

// 3. 退出信号：先交还再退出
let signalQueue = DispatchQueue(label: "app.pomelo.cleaner.fanhelper.signals")
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT, SIGHUP] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: signalQueue)
    source.setEventHandler {
        log.notice("signal \(sig), handing back")
        server.shutdown()
        exit(0)
    }
    source.resume()
    signalSources.append(source)
}

// 4. 睡眠 / 唤醒：睡前交还（Apple 芯片醒来后 Ftst 也可能被固件清掉），醒来后等 App 重新发目标
// iokit_common_msg(x) = 0xE0000000 | x（IOMessage.h 里的宏 Swift 导入不了）
let messageCanSystemSleep: UInt32 = 0xE000_0270
let messageSystemWillSleep: UInt32 = 0xE000_0280
let messageSystemHasPoweredOn: UInt32 = 0xE000_0300
let powerQueue = DispatchQueue(label: "app.pomelo.cleaner.fanhelper.power")
var powerPort: IONotificationPortRef?
var powerNotifier: io_object_t = 0
var rootPowerDomain: io_connect_t = 0
rootPowerDomain = IORegisterForSystemPower(nil, &powerPort, { _, _, messageType, argument in
    switch messageType {
    case messageCanSystemSleep:
        IOAllowPowerChange(rootPowerDomain, Int(bitPattern: argument))
    case messageSystemWillSleep:
        server.systemWillSleep()
        IOAllowPowerChange(rootPowerDomain, Int(bitPattern: argument))
    case messageSystemHasPoweredOn:
        server.systemDidWake()
    default:
        break
    }
}, &powerNotifier)
if rootPowerDomain != 0, let powerPort {
    IONotificationPortSetDispatchQueue(powerPort, powerQueue)
} else {
    log.error("cannot register for sleep notifications")
}

// 5. XPC：只接受同一个团队签名的大肥鱼管家
final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard let clientRequirement else { return false }
        // 系统在每条消息到达时按这个要求检查对方的签名，不符合就断开、消息不会送到
        connection.setCodeSigningRequirement(clientRequirement)
        server.accept(connection)
        return true
    }
}

let listenerDelegate = ListenerDelegate()
let listener = NSXPCListener(machServiceName: FanService.machServiceName)
listener.delegate = listenerDelegate
server.start()
listener.resume()
log.notice("started, protocol \(FanService.protocolVersion)")
dispatchMain()
