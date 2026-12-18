// swift-tools-version: 6.0
import PackageDescription

let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]
/// App 扩展只能用扩展里允许的 API（和 Xcode 的 APPLICATION_EXTENSION_API_ONLY 一样）
let extensionSafe: [SwiftSetting] = [.unsafeFlags(["-application-extension"])]

let package = Package(
    name: "Dafeiyu",
    platforms: [.macOS(.v14)],
    products: [
        // App 的可执行文件打包时改名为 Dafeiyu；命令行工具放在 Contents/Helpers/dafeiyu
        // （APFS 默认不区分大小写，两个文件不能都叫 dafeiyu 放在同一个目录）
        .executable(name: "DafeiyuApp", targets: ["Pomelo"]),
        .executable(name: "dafeiyu", targets: ["PomeloCLI"]),
        // 桌面小组件（WidgetKit 扩展）：打包时放进 Contents/PlugIns/DafeiyuWidgets.appex
        .executable(name: "DafeiyuWidgets", targets: ["DafeiyuWidgets"]),
        // 风扇控制服务（launchd 守护进程，以 root 运行，只做调风扇这一件事）：打包时放进 Contents/Library/HelperTools/
        .executable(name: "DafeiyuFanHelper", targets: ["DafeiyuFanHelper"]),
    ],
    targets: [
        // 扫描 / 删除 / 规则引擎，不依赖 UI，可单测
        .target(name: "PomeloCore", swiftSettings: swift5),
        // App 和桌面小组件共用：大肥鱼配色、小组件的数据快照和视图（不依赖 PomeloCore，能放进 App 扩展）
        .target(name: "DafeiyuWidgetUI", swiftSettings: swift5 + extensionSafe),
        // 风扇控制：SMC 读写、各芯片的切换手动 / 交还顺序、看门狗、曲线和滞后、XPC 协议。
        // App、风扇控制服务、命令行共用；不依赖 PomeloCore，服务的可执行文件保持很小
        .target(name: "DafeiyuFanKit", swiftSettings: swift5),
        // SwiftUI 原生 App
        .executableTarget(name: "Pomelo", dependencies: ["PomeloCore", "DafeiyuWidgetUI", "DafeiyuFanKit"], swiftSettings: swift5),
        // 只读命令行工具：用于在真实磁盘上验证扫描规则（不删除任何东西）
        .executableTarget(name: "PomeloCLI", dependencies: ["PomeloCore", "DafeiyuFanKit"], swiftSettings: swift5),
        // 风扇控制服务（SMAppService 登记的 launchd 守护进程）
        .executableTarget(name: "DafeiyuFanHelper", dependencies: ["DafeiyuFanKit"], swiftSettings: swift5),
        // 桌面小组件扩展：入口和 Xcode 的 App 扩展一样是 _NSExtensionMain，它再调用 @main 的 WidgetBundle
        .executableTarget(
            name: "DafeiyuWidgets", dependencies: ["DafeiyuWidgetUI"],
            swiftSettings: swift5 + extensionSafe,
            linkerSettings: [.unsafeFlags(["-Xlinker", "-application_extension", "-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]),
        .testTarget(name: "PomeloCoreTests", dependencies: ["PomeloCore", "DafeiyuWidgetUI", "DafeiyuFanKit"], swiftSettings: swift5),
    ]
)
