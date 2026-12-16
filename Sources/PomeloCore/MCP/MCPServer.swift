import Foundation

// MCP（Model Context Protocol）服务器：stdio 上的 JSON-RPC 2.0，一行一条消息。
// 新旧两代客户端都支持（规范里叫 dual-era）：
//   - 2026-07-28 起：没有握手，每个请求在 params._meta 里带协议版本；server/discover 查询支持的版本和能力；
//     结果都带 resultType，列表结果带 ttlMs / cacheScope；
//   - 2025-11-25 及以前：先 initialize 握手协商版本，之后的请求按协商的版本处理。

/// 工具的参数（tools/call 的 arguments）
public struct MCPArguments: @unchecked Sendable {
    public let raw: [String: Any]
    public init(_ raw: [String: Any] = [:]) { self.raw = raw }

    public func string(_ key: String) -> String? {
        guard let s = raw[key] as? String else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    public func int(_ key: String) -> Int? {
        if let n = raw[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.intValue }
        if let s = raw[key] as? String { return Int(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    public func bool(_ key: String) -> Bool? {
        if let n = raw[key] as? NSNumber { return n.boolValue }
        if let s = raw[key] as? String { return ["true", "1", "yes"].contains(s.lowercased()) }
        return nil
    }

    public func strings(_ key: String) -> [String]? {
        if let a = raw[key] as? [Any] { return a.compactMap { $0 as? String }.filter { !$0.isEmpty } }
        if let s = string(key) { return [s] }
        return nil
    }

    /// 传了这个参数（值是 null 也算）
    public func has(_ key: String) -> Bool { raw[key] != nil }

    /// 传的是 null 或空字符串：表示“清掉”
    public func isCleared(_ key: String) -> Bool {
        guard let v = raw[key] else { return false }
        if v is NSNull { return true }
        if let s = v as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return false
    }
}

/// 工具的结果：给模型看的文字（JSON），以及同样内容的结构化数据
public struct MCPToolResult: @unchecked Sendable {
    public var text: String
    public var structured: Any?
    public var isError = false

    public init(text: String, structured: Any? = nil, isError: Bool = false) {
        self.text = text
        self.structured = structured
        self.isError = isError
    }

    public static func json<T: Encodable>(_ value: T) throws -> MCPToolResult {
        let enc = JSONEncoder()
        // 键排好序：同样的结果每次输出都一样（方便客户端和模型侧缓存）
        enc.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(value)
        return MCPToolResult(text: String(decoding: data, as: UTF8.self), structured: try? JSONSerialization.jsonObject(with: data))
    }

    public static func error(_ message: String) -> MCPToolResult { MCPToolResult(text: message, isError: true) }
}

/// 工具里抛出的错误：作为 isError 的结果交给模型（让它改参数再试），不是协议错误
public struct MCPToolError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// 工具的提示（tools/list 里的 annotations）：客户端据此决定要不要先问用户
public struct MCPToolAnnotations: Sendable, Equatable {
    public var readOnly: Bool
    public var destructive: Bool
    public var idempotent: Bool
    public var openWorld: Bool

    public init(readOnly: Bool, destructive: Bool = false, idempotent: Bool, openWorld: Bool = false) {
        self.readOnly = readOnly
        self.destructive = destructive
        self.idempotent = idempotent
        self.openWorld = openWorld
    }

    /// 只读、只看本机（大部分工具）
    public static let readOnly = MCPToolAnnotations(readOnly: true, idempotent: true)
    /// 会改东西，但只改大肥鱼管家自己的数据、不删东西（任务看板的写入工具）
    public static func localWrite(idempotent: Bool) -> MCPToolAnnotations {
        MCPToolAnnotations(readOnly: false, destructive: false, idempotent: idempotent)
    }
}

public struct MCPTool: @unchecked Sendable {
    public var name: String
    public var title: String
    public var description: String
    /// JSON Schema（根是 type: object）
    public var inputSchema: [String: Any]
    public var annotations: MCPToolAnnotations
    public var run: @Sendable (MCPArguments) throws -> MCPToolResult

    public init(name: String, title: String, description: String, inputSchema: [String: Any],
                annotations: MCPToolAnnotations = .readOnly,
                run: @escaping @Sendable (MCPArguments) throws -> MCPToolResult) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        self.annotations = annotations
        self.run = run
    }

    var definition: [String: Any] {
        ["name": name, "title": title, "description": description, "inputSchema": inputSchema,
         "annotations": ["title": title, "readOnlyHint": annotations.readOnly, "destructiveHint": annotations.destructive,
                         "idempotentHint": annotations.idempotent, "openWorldHint": annotations.openWorld]]
    }
}

/// 写 inputSchema 用的小工具
public enum MCPSchema {
    public static func object(_ properties: [String: [String: Any]] = [:], required: [String] = []) -> [String: Any] {
        var s: [String: Any] = ["type": "object", "properties": properties, "additionalProperties": false]
        if !required.isEmpty { s["required"] = required }
        return s
    }

    public static func string(_ description: String, oneOf values: [String]? = nil) -> [String: Any] {
        var s: [String: Any] = ["type": "string", "description": description]
        if let values { s["enum"] = values }
        return s
    }

    public static func integer(_ description: String, minimum: Int? = nil, maximum: Int? = nil) -> [String: Any] {
        var s: [String: Any] = ["type": "integer", "description": description]
        if let minimum { s["minimum"] = minimum }
        if let maximum { s["maximum"] = maximum }
        return s
    }

    public static func boolean(_ description: String) -> [String: Any] { ["type": "boolean", "description": description] }

    public static func strings(_ description: String) -> [String: Any] {
        ["type": "array", "items": ["type": "string"], "description": description]
    }

    /// 字符串，或者 null（表示清掉这个值）
    public static func nullableString(_ description: String) -> [String: Any] {
        ["type": ["string", "null"], "description": description]
    }
}

public final class MCPServer: @unchecked Sendable {
    /// 无状态的新版本（请求自带版本）
    public static let modernVersions = ["2026-07-28"]
    /// 要先 initialize 的旧版本，新的在前
    public static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    public static var supportedVersions: [String] { modernVersions + legacyVersions }

    public enum ErrorCode {
        public static let parse = -32700
        public static let invalidRequest = -32600
        public static let methodNotFound = -32601
        public static let invalidParams = -32602
        public static let internalError = -32603
        public static let unsupportedProtocolVersion = -32022
    }

    public let name: String
    public let title: String
    public let version: String
    public let instructions: String
    public let tools: [MCPTool]
    /// 旧版客户端 initialize 时协商出的版本（整个 stdio 进程用这一个）
    private let negotiated = Locked<String?>(nil)

    public init(name: String, title: String, version: String, instructions: String, tools: [MCPTool]) {
        self.name = name
        self.title = title
        self.version = version
        self.instructions = instructions
        self.tools = tools
    }

    public var negotiatedVersion: String? { negotiated.withLock { $0 } }

    var serverInfo: [String: Any] { ["name": name, "title": title, "version": version] }

    // MARK: 入口

    /// 处理一行输入，返回要写回的一行；通知和空行没有回复
    public func handle(line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let json = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8), options: [.fragmentsAllowed]) else {
            return Self.encode(Self.errorResponse(id: NSNull(), code: ErrorCode.parse, message: "Parse error"))
        }
        if let batch = json as? [Any] {
            // JSON-RPC 批量请求（只有 2025-03-26 允许，收到了也照常处理）
            guard !batch.isEmpty else {
                return Self.encode(Self.errorResponse(id: NSNull(), code: ErrorCode.invalidRequest, message: "Invalid Request"))
            }
            let replies = batch.compactMap { handle(message: $0) }
            return replies.isEmpty ? nil : Self.encode(replies)
        }
        return handle(message: json).map(Self.encode)
    }

    /// 是不是工具调用（可能要几秒；CLI 把它放到后台线程，不挡住别的请求）
    public static func isToolCall(_ line: String) -> Bool { line.contains("\"tools/call\"") }

    /// 处理一条解析好的消息，返回回复（通知没有回复）
    public func handle(message: Any) -> [String: Any]? {
        guard let msg = message as? [String: Any], msg["jsonrpc"] as? String == "2.0" else {
            return Self.errorResponse(id: NSNull(), code: ErrorCode.invalidRequest, message: "Invalid Request")
        }
        let id = msg["id"]
        guard let method = msg["method"] as? String else {
            // 客户端发来的回复：我们从不发请求，忽略
            if msg["result"] != nil || msg["error"] != nil { return nil }
            return Self.errorResponse(id: id ?? NSNull(), code: ErrorCode.invalidRequest, message: "Invalid Request")
        }
        // 通知（notifications/initialized、notifications/cancelled……）不回复
        guard let id else { return nil }
        let params = msg["params"] as? [String: Any] ?? [:]
        let meta = params["_meta"] as? [String: Any]
        if let requested = meta?["io.modelcontextprotocol/protocolVersion"] as? String {
            guard Self.modernVersions.contains(requested) else {
                return Self.errorResponse(id: id, code: ErrorCode.unsupportedProtocolVersion, message: "Unsupported protocol version",
                                          data: ["supported": Self.supportedVersions, "requested": requested])
            }
            return modern(method, params, id: id)
        }
        if method == "server/discover" { return modern(method, params, id: id) }
        return legacy(method, params, id: id)
    }

    // MARK: 新版（2026-07-28）

    private func modern(_ method: String, _ params: [String: Any], id: Any) -> [String: Any] {
        var result: [String: Any]
        switch method {
        case "server/discover":
            result = ["supportedVersions": Self.supportedVersions, "capabilities": ["tools": [String: Any]()],
                      "instructions": instructions, "ttlMs": 3_600_000, "cacheScope": "public"]
        case "tools/list":
            result = ["tools": tools.map(\.definition), "ttlMs": 3_600_000, "cacheScope": "public"]
        case "tools/call":
            switch call(params, structured: true, structuredMustBeObject: false) {
            case .success(let r): result = r
            case .failure(let e): return Self.errorResponse(id: id, code: e.code, message: e.message)
            }
        default:
            return Self.errorResponse(id: id, code: ErrorCode.methodNotFound, message: "Method not found: \(method)")
        }
        result["resultType"] = "complete"
        result["_meta"] = ["io.modelcontextprotocol/serverInfo": serverInfo]
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    // MARK: 旧版（initialize 握手）

    private func legacy(_ method: String, _ params: [String: Any], id: Any) -> [String: Any] {
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            // 支持就用客户端要的，不支持就给我们支持的最新旧版，由客户端决定还连不连
            let v = Self.legacyVersions.contains(requested) ? requested : Self.legacyVersions[0]
            negotiated.withLock { $0 = v }
            return Self.success(id, ["protocolVersion": v, "capabilities": ["tools": ["listChanged": false]],
                                     "serverInfo": serverInfo, "instructions": instructions])
        case "ping":
            return Self.success(id, [:])
        case "tools/list":
            return Self.success(id, ["tools": tools.map(\.definition)])
        case "tools/call":
            // structuredContent 从 2025-06-18 起才有
            let v = negotiatedVersion ?? Self.legacyVersions[0]
            switch call(params, structured: v >= "2025-06-18", structuredMustBeObject: true) {
            case .success(let r): return Self.success(id, r)
            case .failure(let e): return Self.errorResponse(id: id, code: e.code, message: e.message)
            }
        default:
            return Self.errorResponse(id: id, code: ErrorCode.methodNotFound, message: "Method not found: \(method)")
        }
    }

    // MARK: 工具调用

    struct CallFailure: Error { let code: Int; let message: String }

    private func call(_ params: [String: Any], structured: Bool, structuredMustBeObject: Bool) -> Result<[String: Any], CallFailure> {
        guard let name = params["name"] as? String else {
            return .failure(CallFailure(code: ErrorCode.invalidParams, message: "Missing tool name"))
        }
        guard let tool = tools.first(where: { $0.name == name }) else {
            return .failure(CallFailure(code: ErrorCode.invalidParams, message: "Unknown tool: \(name)"))
        }
        let args = MCPArguments(params["arguments"] as? [String: Any] ?? [:])
        let output: MCPToolResult
        do {
            output = try tool.run(args)
        } catch {
            output = .error("\(error)")
        }
        var result: [String: Any] = ["content": [["type": "text", "text": output.text]]]
        if output.isError {
            result["isError"] = true
        } else if structured, let s = output.structured, !structuredMustBeObject || s is [String: Any] {
            result["structuredContent"] = s
        }
        return .success(result)
    }

    // MARK: JSON-RPC

    static func success(_ id: Any, _ result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func errorResponse(id: Any, code: Int, message: String, data: [String: Any]? = nil) -> [String: Any] {
        var error: [String: Any] = ["code": code, "message": message]
        if let data { error["data"] = data }
        return ["jsonrpc": "2.0", "id": id, "error": error]
    }

    /// 编码成一行（JSON 字符串里的换行会被转义，不会断行）
    public static func encode(_ object: Any) -> String {
        if JSONSerialization.isValidJSONObject(object),
           let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys]) {
            return String(decoding: data, as: UTF8.self)
        }
        // 不应该发生：回复里有不能编码的值
        let id = (object as? [String: Any])?["id"]
        let fallback = errorResponse(id: id.flatMap { JSONSerialization.isValidJSONObject([$0]) ? $0 : nil } ?? NSNull(),
                                     code: ErrorCode.internalError, message: "Internal error: response could not be encoded")
        let data = (try? JSONSerialization.data(withJSONObject: fallback)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
