import Darwin
import Foundation

// 服务与端口：正在监听的端口（是哪个进程、哪个目录里跑的）、Homebrew 服务、容器、后台任务（用户的 LaunchAgents）。
// 只读检测；结束进程 / 启停服务由界面确认后执行。安全、VPN、终端管控类软件不提供操作。

// MARK: - 端口

public struct ListeningPort: Codable, Sendable, Identifiable, Hashable {
    public var id: String { "\(pid)|\(port)" }
    public var port: Int
    /// 监听的地址：* / 127.0.0.1 / [::1]
    public var addresses: [String]
    public var pid: Int32
    /// 进程名
    public var process: String
    public var user: String?
    /// 完整命令行
    public var command: String?
    /// 工作目录（看得出是哪个项目）
    public var cwd: String?
    /// 映射到这个端口的容器
    public var container: String?
    /// 系统进程或受保护的软件：不提供结束
    public var isProtected: Bool = false
    /// 进程的启动时间（Unix 秒）。进程号会被系统回收再用，结束之前靠它核对“现在这个进程号还是不是列表里的那个进程”。
    /// 只在内存里用，不进 JSON（命令行 / MCP 的输出不变）
    public var startedAt: Double? = nil

    enum CodingKeys: String, CodingKey { case port, addresses, pid, process, user, command, cwd, container, isProtected }

    /// 只在本机能访问
    public var isLocalOnly: Bool { addresses.allSatisfy { $0.hasPrefix("127.") || $0 == "[::1]" || $0 == "localhost" } }
}

public enum Ports {
    /// 正在监听的 TCP 端口（当前用户能看到的进程）
    public static func listening(enrich: Bool = true) -> [ListeningPort] {
        let r = Shell.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pcLn"], timeout: 10)
        var ports = parse(r.stdout)
        var started: [Int32: Double] = [:]
        for i in ports.indices {
            let pid = ports[i].pid
            if started[pid] == nil, let t = startTime(of: pid) { started[pid] = t }
            ports[i].startedAt = started[pid]
        }
        if enrich { ports = self.enrich(ports) }
        return ports
    }

    /// 进程的启动时间（Unix 秒，精确到微秒）；进程不在了返回 nil
    static func startTime(of pid: Int32) -> Double? {
        guard pid > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size >= MemoryLayout<kinfo_proc>.stride,
              info.kp_proc.p_pid == pid else { return nil }
        let t = info.kp_proc.p_un.__p_starttime
        return Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000
    }

    /// 解析 `lsof -F pcLn`：p 进程号、c 进程名、L 用户、n 地址:端口
    static func parse(_ text: String) -> [ListeningPort] {
        var byKey: [String: ListeningPort] = [:]
        var order: [String] = []
        var pid: Int32 = 0, name = "", user: String?
        for line in text.split(separator: "\n") {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p": pid = Int32(value) ?? 0; name = ""; user = nil
            case "c": name = value
            case "L": user = value
            case "n":
                // *:3000、127.0.0.1:5432、[::1]:8080
                guard let colon = value.lastIndex(of: ":"), let port = Int(value[value.index(after: colon)...]) else { continue }
                let address = String(value[..<colon])
                let key = "\(pid)|\(port)"
                if var p = byKey[key] {
                    if !p.addresses.contains(address) { p.addresses.append(address) }
                    byKey[key] = p
                } else {
                    byKey[key] = ListeningPort(port: port, addresses: [address], pid: pid, process: name, user: user)
                    order.append(key)
                }
            default: break
            }
        }
        return order.compactMap { byKey[$0] }.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) }
    }

    /// 补上完整命令行、工作目录、是否受保护
    static func enrich(_ ports: [ListeningPort]) -> [ListeningPort] {
        let pids = Array(Set(ports.map(\.pid))).filter { $0 > 0 }
        guard !pids.isEmpty else { return ports }
        let list = pids.map(String.init).joined(separator: ",")
        var commands: [Int32: String] = [:]
        let ps = Shell.run("/bin/ps", ["-ww", "-o", "pid=,args=", "-p", list], timeout: 10)
        for line in ps.stdout.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard let space = t.firstIndex(of: " "), let pid = Int32(t[..<space]) else { continue }
            commands[pid] = t[space...].trimmingCharacters(in: .whitespaces)
        }
        var cwds: [Int32: String] = [:]
        let lsof = Shell.run("/usr/sbin/lsof", ["-a", "-p", list, "-d", "cwd", "-F", "pn"], timeout: 10)
        var current: Int32 = 0
        for line in lsof.stdout.split(separator: "\n") {
            if line.hasPrefix("p") { current = Int32(line.dropFirst()) ?? 0 }
            if line.hasPrefix("n") { cwds[current] = String(line.dropFirst()) }
        }
        let me = getpid()
        return ports.map { p in
            var p = p
            p.command = commands[p.pid]
            if let cwd = cwds[p.pid], cwd != "/" { p.cwd = cwd }
            let path = p.command?.split(separator: " ").first.map(String.init) ?? ""
            p.isProtected = p.pid == me || p.pid < 100 || path.hasPrefix("/System/") || path.hasPrefix("/usr/libexec/")
                || path.hasPrefix("/usr/sbin/") || ProtectedSoftware.matches(p.process) || ProtectedSoftware.matches(path)
            return p
        }
    }

    /// 结束进程：先 SIGTERM，force 时 SIGKILL。返回错误说明。
    /// 只凭进程号，不知道它还是不是当初看到的那个进程——界面上请用下面带 ListeningPort 的那个
    public static func terminate(_ pid: Int32, force: Bool) -> String? {
        guard pid > 1, pid != getpid() else { return L("不能结束这个进程") }
        if kill(pid, force ? SIGKILL : SIGTERM) == 0 { return nil }
        return errno == EPERM ? L("没有权限结束这个进程（属于其他用户或系统）") : String(cString: strerror(errno))
    }

    /// 结束列表里这一项对应的进程。
    /// 列表可能已经在屏幕上放了很久（确认框也可能开着没点）：那个进程退出以后，进程号会被系统分给别的进程，
    /// 照着旧进程号发信号就杀错了。所以先核对启动时间——同一个进程号、同一个启动时间才是同一个进程。
    /// 核对和发信号之间仍然隔着几微秒，系统没有提供“按进程身份发信号”的办法，只能把这个空当从几分钟缩到几乎没有
    public static func terminate(_ port: ListeningPort, force: Bool) -> String? {
        guard port.pid > 1, port.pid != getpid() else { return L("不能结束这个进程") }
        guard let now = startTime(of: port.pid) else { return L("这个进程已经退出了") }
        // 没有启动时间的条目（不是 listening() 给出来的）没法核对，只能照旧
        if let listed = port.startedAt, listed != now {
            return L("进程号 \(port.pid) 现在是另一个进程了，请刷新列表后再试")
        }
        return terminate(port.pid, force: force)
    }
}

// MARK: - Homebrew 服务

public struct BrewService: Codable, Sendable, Identifiable, Hashable {
    public var id: String { name }
    public var name: String
    /// started / stopped / none / error / scheduled / unknown
    public var status: String
    public var user: String?
    public var file: String?
    public var exitCode: Int?

    public var isRunning: Bool { status == "started" || status == "scheduled" }
}

public enum BrewServices {
    struct Item: Decodable {
        let name: String
        let status: String?
        let user: String?
        let file: String?
        let exit_code: Int?
    }

    public static func list(env: LoginEnvironment) -> [BrewService]? {
        guard let prefix = Homebrew.prefix(env) else { return nil }
        let r = Shell.run(Paths.join(prefix, "bin/brew"), ["services", "list", "--json"], timeout: 30, environment: env.processEnvironment)
        guard let items = try? JSONDecoder().decode([Item].self, from: Data(r.stdout.utf8)) else { return [] }
        return items.map { BrewService(name: $0.name, status: $0.status ?? "unknown", user: $0.user, file: $0.file, exitCode: $0.exit_code) }
    }

    public static func command(_ action: String, _ name: String) -> [String] { ["brew", "services", action, name] }
}

// MARK: - 容器

public struct ContainerInfo: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var image: String
    /// running / exited / paused / created …
    public var state: String
    /// “Up 3 days (healthy)”
    public var status: String
    public var ports: String
    /// docker compose 项目
    public var project: String?
    public var projectDir: String?

    public var isRunning: Bool { state == "running" }

    /// 映射到本机的端口（127.0.0.1:5432->5432/tcp → 5432）
    public var hostPorts: [Int] {
        ports.split(separator: ",").compactMap { part -> Int? in
            guard let arrow = part.range(of: "->") else { return nil }
            let host = part[..<arrow.lowerBound]
            guard let colon = host.lastIndex(of: ":") else { return nil }
            return Int(host[host.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
    }
}

public struct ContainerEngine: Codable, Sendable {
    /// colima / Docker Desktop / OrbStack / 其他
    public var name: String
    public var running: Bool
    public var detail: String?
    /// colima 的实例名（默认实例为 nil）
    public var profile: String? = nil
}

public struct ContainersScan: Codable, Sendable {
    public var dockerAvailable: Bool
    public var engines: [ContainerEngine] = []
    public var containers: [ContainerInfo] = []
    public var error: String?
}

public enum Containers {
    struct PSItem: Decodable {
        let ID: String
        let Names: String
        let Image: String
        let State: String?
        let Status: String?
        let Ports: String?
        let Labels: String?
    }

    public static func scan(env: LoginEnvironment) -> ContainersScan {
        var result = ContainersScan(dockerAvailable: env.which("docker") != nil)
        if env.which("colima") != nil {
            let r = env.run("colima", ["list", "--json"], timeout: 15)
            for line in r.stdout.split(separator: "\n") {
                guard let d = line.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
                let status = j["status"] as? String ?? ""
                let profile = (j["name"] as? String).flatMap { $0.isEmpty || $0 == "default" ? nil : $0 }
                result.engines.append(ContainerEngine(name: "colima" + (profile.map { L("（\($0)）") } ?? ""),
                                                      running: status.lowercased() == "running",
                                                      detail: [j["runtime"] as? String, (j["cpus"] as? Int).map { L("\($0) 核") },
                                                               (j["memory"] as? Int64).map { ByteFormat.string($0) }].compactMap { $0 }.joined(separator: " · "),
                                                      profile: profile))
            }
        }
        if Paths.exists("/Applications/Docker.app") {
            let running = Shell.run("/usr/bin/pgrep", ["-x", "com.docker.backend"], timeout: 5).ok
            result.engines.append(ContainerEngine(name: "Docker Desktop", running: running))
        }
        if Paths.exists("/Applications/OrbStack.app") {
            let running = Shell.run("/usr/bin/pgrep", ["-x", "OrbStack"], timeout: 5).ok
            result.engines.append(ContainerEngine(name: "OrbStack", running: running))
        }
        guard result.dockerAvailable else { return result }
        let r = env.run("docker", ["ps", "-a", "--no-trunc", "--format", "{{json .}}"], timeout: 15)
        if !r.ok {
            result.error = r.stderr.contains("Cannot connect") || r.stderr.contains("daemon") ? L("Docker 没有在运行") : String(r.stderr.prefix(200))
            return result
        }
        result.containers = parsePS(r.stdout)
        return result
    }

    static func parsePS(_ text: String) -> [ContainerInfo] {
        text.split(separator: "\n").compactMap { line in
            guard let item = try? JSONDecoder().decode(PSItem.self, from: Data(line.utf8)) else { return nil }
            var labels: [String: String] = [:]
            for pair in (item.Labels ?? "").split(separator: ",") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                if kv.count == 2 { labels[String(kv[0])] = String(kv[1]) }
            }
            return ContainerInfo(id: String(item.ID.prefix(12)), name: item.Names, image: item.Image, state: item.State ?? "",
                                 status: item.Status ?? "", ports: item.Ports ?? "", project: labels["com.docker.compose.project"],
                                 projectDir: labels["com.docker.compose.project.working_dir"])
        }.sorted { ($0.project ?? "~", $0.name) < ($1.project ?? "~", $1.name) }
    }

    public static func command(_ action: String, _ id: String) -> [String] {
        action == "logs" ? ["docker", "logs", "--tail", "200", id] : ["docker", action, id]
    }
}

// MARK: - 后台任务（用户的 LaunchAgents）

public struct LaunchAgent: Codable, Sendable, Identifiable, Hashable {
    public var id: String { label }
    public var label: String
    public var plist: String
    /// 运行的程序
    public var program: String?
    public var runAtLoad: Bool
    public var keepAlive: Bool
    /// 已加载
    public var loaded: Bool
    public var pid: Int32?
    public var lastExit: Int32?
    /// 安全 / VPN / 终端管控等，不提供停用
    public var isProtected: Bool
}

public enum LaunchAgents {
    public static func scan(home: String = Paths.home) -> [LaunchAgent] {
        // launchctl list：PID  Status  Label
        var status: [String: (Int32?, Int32?)] = [:]
        let r = Shell.run("/bin/launchctl", ["list"], timeout: 10)
        for line in r.stdout.split(separator: "\n").dropFirst() {
            let cols = line.split(separator: "\t").map(String.init)
            guard cols.count >= 3 else { continue }
            status[cols[2]] = (Int32(cols[0]), Int32(cols[1]))
        }
        let dir = Paths.join(home, "Library/LaunchAgents")
        var out: [LaunchAgent] = []
        for name in Paths.children(dir) where name.hasSuffix(".plist") {
            let path = Paths.join(dir, name)
            guard let dict = NSDictionary(contentsOfFile: path) as? [String: Any] else { continue }
            let label = dict["Label"] as? String ?? String(name.dropLast(6))
            let program = (dict["Program"] as? String) ?? (dict["ProgramArguments"] as? [String])?.joined(separator: " ")
            let keepAlive = (dict["KeepAlive"] as? Bool) ?? (dict["KeepAlive"] is [String: Any])
            let s = status[label]
            out.append(LaunchAgent(label: label, plist: path, program: program, runAtLoad: dict["RunAtLoad"] as? Bool ?? false,
                                   keepAlive: keepAlive, loaded: s != nil, pid: s?.0, lastExit: s?.1,
                                   isProtected: ProtectedSoftware.matches(label) || ProtectedSoftware.matches(program ?? "")))
        }
        return out.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }

    /// 停用（本次登录）：从 launchd 卸载
    public static func stopCommand(_ a: LaunchAgent) -> [String] { ["/bin/launchctl", "bootout", "gui/\(getuid())/\(a.label)"] }
    /// 启用：重新加载
    public static func startCommand(_ a: LaunchAgent) -> [String] { ["/bin/launchctl", "bootstrap", "gui/\(getuid())", a.plist] }
    /// 重启：kickstart -k
    public static func restartCommand(_ a: LaunchAgent) -> [String] { ["/bin/launchctl", "kickstart", "-k", "gui/\(getuid())/\(a.label)"] }
}
