import Foundation
import Security

// 签名检查：服务只接受“同一个开发团队签名的大肥鱼管家”的连接，App 也只信任同一个团队签名的服务。
//
// 服务在启动时读一次自己的签名（团队 ID），之后每个连接都按这份要求检查——不在连接时才去读磁盘上自己的文件：
// 覆盖安装新版后旧文件已经被换掉，那时再读会读到新文件或读不到，旧服务就会把所有连接都拒掉（Fanito 公开的返工教训）。
// 临时签名（ad-hoc）没有团队 ID：服务拒绝所有连接，App 也不去登记服务（macOS 不允许临时签名的 App 装这种守护进程）。

public struct CodeSigningInfo: Equatable, Sendable {
    public var identifier: String?
    public var teamID: String?

    public init(identifier: String?, teamID: String?) {
        self.identifier = identifier
        self.teamID = teamID
    }

    /// 没有团队 ID：临时签名（ad-hoc）或者没签名
    public var isAdHoc: Bool { teamID == nil }

    /// 本进程的签名
    public static func current() -> CodeSigningInfo {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return CodeSigningInfo(identifier: nil, teamID: nil) }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else {
            return CodeSigningInfo(identifier: nil, teamID: nil)
        }
        return read(staticCode)
    }

    /// 磁盘上某个文件 / 包的签名
    public static func of(url: URL) -> CodeSigningInfo {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let staticCode else {
            return CodeSigningInfo(identifier: nil, teamID: nil)
        }
        return read(staticCode)
    }

    private static func read(_ code: SecStaticCode) -> CodeSigningInfo {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return CodeSigningInfo(identifier: nil, teamID: nil) }
        let team = (dict[kSecCodeInfoTeamIdentifier as String] as? String).flatMap { FanCodeRequirement.isValidTeamID($0) ? $0 : nil }
        return CodeSigningInfo(identifier: dict[kSecCodeInfoIdentifier as String] as? String, teamID: team)
    }
}

public enum FanCodeRequirement {
    /// 团队 ID 是 10 位大写字母和数字（拼进要求字符串前先检查，免得被注入）
    public static func isValidTeamID(_ s: String) -> Bool {
        s.utf8.count == 10 && s.utf8.allSatisfy { (65...90).contains($0) || (48...57).contains($0) }
    }

    /// 签名要求：Apple 签发的证书链、指定的签名标识、证书的团队（OU）一致
    public static func requirement(identifier: String, teamID: String) -> String? {
        guard isValidTeamID(teamID), !identifier.isEmpty,
              identifier.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) else { return nil }
        return "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(teamID)\""
    }

    /// 服务检查客户端用：同一个团队签名的大肥鱼管家
    public static func client(teamID: String) -> String? {
        requirement(identifier: FanService.clientIdentifier, teamID: teamID)
    }

    /// App 检查服务用：同一个团队签名的风扇控制服务
    public static func helper(teamID: String) -> String? {
        requirement(identifier: FanService.helperIdentifier, teamID: teamID)
    }

    /// 先确认自身标识，不能由同团队其他工具（例如命令行程序）的签名推导出连接权限。
    public static func client(forHelper signing: CodeSigningInfo) -> String? {
        guard signing.identifier == FanService.helperIdentifier, let team = signing.teamID else { return nil }
        return client(teamID: team)
    }

    public static func helper(forClient signing: CodeSigningInfo) -> String? {
        guard signing.identifier == FanService.clientIdentifier, let team = signing.teamID else { return nil }
        return helper(teamID: team)
    }

    /// 登记前校验磁盘上的服务。连接时仍由 XPC 逐条验证实际通信的进程。
    public static func validatesHelper(at url: URL, forClient signing: CodeSigningInfo) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard let text = helper(forClient: signing),
              SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}
