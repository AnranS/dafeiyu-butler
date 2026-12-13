// swift-tools-version: 6.0
import PackageDescription

let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Dafeiyu",
    platforms: [.macOS(.v14)],
    products: [
        // App 的可执行文件打包时改名为 Dafeiyu；命令行工具放在 Contents/Helpers/dafeiyu
        // （APFS 默认不区分大小写，两个文件不能都叫 dafeiyu 放在同一个目录）
        .executable(name: "DafeiyuApp", targets: ["Pomelo"]),
        .executable(name: "dafeiyu", targets: ["PomeloCLI"]),
    ],
    targets: [
        // 扫描 / 删除 / 规则引擎，不依赖 UI，可单测
        .target(name: "PomeloCore", swiftSettings: swift5),
        // SwiftUI 原生 App
        .executableTarget(name: "Pomelo", dependencies: ["PomeloCore"], swiftSettings: swift5),
        // 只读命令行工具：用于在真实磁盘上验证扫描规则（不删除任何东西）
        .executableTarget(name: "PomeloCLI", dependencies: ["PomeloCore"], swiftSettings: swift5),
        .testTarget(name: "PomeloCoreTests", dependencies: ["PomeloCore"], swiftSettings: swift5),
    ]
)
