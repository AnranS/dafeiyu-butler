import Foundation
import IOKit

// 真机上的 SMC：IOKit 的 AppleSMC 用户客户端。
// 调用方式（连接类型 0、选择子 2、80 字节的参数结构体，命令 9 读键信息 / 5 读 / 6 写 / 8 按序号读键名）
// 是 macos-smc-fan（MIT）的研究文档和 Stats（MIT）里记下的公开事实；结构体布局和 PomeloCore 里只读的 SMCReader 一样。
// 读谁都能读；写只有 root 能写（风扇控制服务里才会写），普通进程写会得到 kIOReturnNotPrivileged。

public final class IOKitSMCBus: SMCBus, @unchecked Sendable {
    private struct Vers { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0; var release: UInt16 = 0 }
    private struct PLimit { var version: UInt16 = 0, length: UInt16 = 0; var cpu: UInt32 = 0, gpu: UInt32 = 0, mem: UInt32 = 0 }
    /// 末尾的 pad 让布局与 C 结构体一致（Swift 嵌套结构体不带尾部填充）
    private struct KeyInfo { var dataSize: UInt32 = 0, dataType: UInt32 = 0; var attributes: UInt8 = 0; var pad: (UInt8, UInt8, UInt8) = (0, 0, 0) }
    private struct Param {
        var key: UInt32 = 0
        var vers = Vers()
        var pLimit = PLimit()
        var keyInfo = KeyInfo()
        var result: UInt8 = 0, status: UInt8 = 0, data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
            (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }

    private enum Command: UInt8 {
        case readBytes = 5, writeBytes = 6, readIndex = 8, readKeyInfo = 9
    }

    private var connection: io_connect_t = 0
    private let lock = NSLock()
    /// 键的大小和类型不会变：查过一次就记住
    private var infos: [UInt32: (size: Int, type: String)] = [:]

    public init() throws {
        precondition(MemoryLayout<Param>.stride == 80, "SMC param layout")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { throw SMCError.unavailable }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS, connection != 0 else {
            connection = 0
            throw SMCError.unavailable
        }
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    private static func typeName(_ v: UInt32) -> String {
        String(decoding: [24, 16, 8, 0].map { UInt8((v >> UInt32($0)) & 0xFF) }, as: UTF8.self)
    }

    private func call(_ input: inout Param) throws -> Param {
        var out = Param()
        var outSize = MemoryLayout<Param>.stride
        let kr = IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<Param>.stride, &out, &outSize)
        if kr == kIOReturnNotPrivileged { throw SMCError.notPrivileged }
        guard kr == KERN_SUCCESS else { throw SMCError.ioKit(kr) }
        return out
    }

    private func info(_ key: SMCKey) throws -> (size: Int, type: String) {
        if let known = infos[key.code] { return known }
        var p = Param()
        p.key = key.code
        p.data8 = Command.readKeyInfo.rawValue
        let out = try call(&p)
        if out.result == SMCError.notFoundCode { throw SMCError.keyNotFound(key.name) }
        guard out.result == 0 else { throw SMCError.firmware(out.result) }
        let size = Int(out.keyInfo.dataSize)
        guard size > 0, size <= 32 else { throw SMCError.keyNotFound(key.name) }
        let found = (size, Self.typeName(out.keyInfo.dataType))
        infos[key.code] = found
        return found
    }

    public func read(_ key: SMCKey) throws -> SMCValue {
        lock.lock()
        defer { lock.unlock() }
        let inf = try info(key)
        var p = Param()
        p.key = key.code
        p.keyInfo.dataSize = UInt32(inf.size)
        p.data8 = Command.readBytes.rawValue
        let out = try call(&p)
        if out.result == SMCError.notFoundCode { throw SMCError.keyNotFound(key.name) }
        guard out.result == 0 else { throw SMCError.firmware(out.result) }
        let bytes = withUnsafeBytes(of: out.bytes) { Array($0.prefix(inf.size)) }
        return SMCValue(type: inf.type, bytes: bytes)
    }

    public func write(_ key: SMCKey, _ bytes: [UInt8]) throws {
        lock.lock()
        defer { lock.unlock() }
        let inf = try info(key)
        guard bytes.count == inf.size else { throw SMCError.sizeMismatch(key.name) }
        var p = Param()
        p.key = key.code
        p.keyInfo.dataSize = UInt32(inf.size)
        p.data8 = Command.writeBytes.rawValue
        withUnsafeMutableBytes(of: &p.bytes) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
        }
        let out = try call(&p)
        guard out.result == 0 else { throw SMCError.firmware(out.result) }
    }

    public func keyCount() throws -> Int {
        let v = try read(SMCKey.keyCount)
        guard let n = v.number else { throw SMCError.unsupportedType("#KEY", v.type) }
        return Int(n)
    }

    public func key(at index: Int) throws -> SMCKey {
        lock.lock()
        defer { lock.unlock() }
        var p = Param()
        p.data8 = Command.readIndex.rawValue
        p.data32 = UInt32(index)
        let out = try call(&p)
        guard out.result == 0 else { throw SMCError.firmware(out.result) }
        return SMCKey(code: out.key)
    }
}
