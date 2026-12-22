#if STORE_PREVIEW
import AppKit
import SwiftUI

// This program is compiled only by scripts/store_screenshots.sh. Its sample
// directory is private, short lived and entirely separate from the user's files.
@main
enum StoreScreenshots {
    @MainActor static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let locale = L10n.language
        let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let root = work.appendingPathComponent(storeText("创作资料", "Studio"))
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try sampleFiles(in: root)
        for (index, pane) in StorePane.allCases.enumerated() {
            let session = StoreSession()
            session.analyzeSample(root)
            while session.busy { try await Task.sleep(for: .milliseconds(60)) }
            guard let result = session.result, result.largeFiles.count > 8, result.duplicates.count > 3 else {
                fatalError(session.issue ?? "The sample folder did not produce the expected scan.")
            }
            session.pane = pane
            if pane == .large {
                for i in [1, 3] {
                    let file = result.largeFiles[i]
                    session.setSelected(true, path: file.path, size: file.size)
                }
            }
            if pane == .duplicates {
                for group in result.duplicates.prefix(3) {
                    if let file = group.files.first(where: { $0.path.contains("/" + storeText("分享副本", "Shared copies") + "/") }) {
                        session.setSelected(true, path: file.path, size: file.size)
                    }
                }
            }
            let filename = ["01-space", "02-large", "03-duplicates"][index] + ".png"
            let page = StoreWorkspace(session: session)
                .environment(\.locale, Locale(identifier: locale))
                .environment(\.colorScheme, .light)
                .environment(\.controlActiveState, .key)
                .frame(width: 1088, height: 680)
                .background(Color(nsColor: .windowBackgroundColor))
            try await snapshot(page, to: output.appendingPathComponent(filename))
            print("\(locale) · \(filename)")
        }
    }

    // No window is ordered onto the screen. Giving AppKit a backing window
    // allows SwiftUI's native lists to lay out and draw their visible rows.
    @MainActor static func snapshot(_ content: some View, to output: URL) async throws {
        let rect = CGRect(x: 0, y: 0, width: 1088, height: 680)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        let host = NSHostingView(rootView: content)
        window.contentView = host
        host.frame = rect
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(350))
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        let width = 2880, height = 1800
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                          isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { throw CocoaError(.fileWriteUnknown) }
        rep.size = rect.size
        host.cacheDisplay(in: rect, to: rep)
        guard let cg = rep.cgImage,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: output, options: .atomic)
    }

    static func sampleFiles(in root: URL) throws {
        let samples: [(String, String, Int)] = [
            ("旅行短片/灯塔与海岸.mov", "Travel films/Coast and lighthouse.mov", 282),
            ("旅行短片/第一版剪辑.mp4", "Travel films/First cut.mp4", 235),
            ("照片归档/山间露营.zip", "Photo archives/Camping trip.zip", 207),
            ("录屏/剪辑流程演示.mov", "Screen captures/Editing walkthrough.mov", 189),
            ("设计稿/展览海报.psd", "Design/Exhibition poster.psd", 168),
            ("声音素材/雨夜录音.wav", "Audio/Rain at night.wav", 156),
            ("照片归档/海边日落.zip", "Photo archives/Sunset.zip", 142),
            ("航拍/群山之间.mp4", "Aerial video/Between the peaks.mp4", 124),
            ("插画/夏日市集.psd", "Illustration/Summer market.psd", 118),
            ("演示文稿/拍摄计划.pdf", "Presentations/Production plan.pdf", 105),
            ("设计稿/海岛地图.pdf", "Design/Island map.pdf", 63),
            ("声音素材/海浪.wav", "Audio/Ocean waves.wav", 36),
            ("插画/明信片.png", "Illustration/Postcard.png", 24),
            ("文档/相册样稿.pdf", "Documents/Album proof.pdf", 18),
            ("文档/分镜草图.png", "Documents/Storyboard.png", 11),
        ]
        let fm = FileManager.default
        let copies = root.appendingPathComponent(storeText("分享副本", "Shared copies"))
        try fm.createDirectory(at: copies, withIntermediateDirectories: true)
        // On APFS one seed file plus truncated clones keeps temporary disk use low.
        let seed = root.deletingLastPathComponent().appendingPathComponent("sample")
        if !fm.fileExists(atPath: seed.path) {
            let block = Data(repeating: 0x41, count: 1_000_000)
            _ = fm.createFile(atPath: seed.path, contents: nil)
            let stream = try FileHandle(forWritingTo: seed)
            for _ in 0..<282 { try stream.write(contentsOf: block) }
            try stream.close()
        }
        for (index, sample) in samples.enumerated() {
            let (zh, en, mb) = sample
            let file = root.appendingPathComponent(storeText(zh, en))
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: seed, to: file)
            let stream = try FileHandle(forWritingTo: file)
            try stream.truncate(atOffset: UInt64(mb) * 1_000_000)
            try stream.close()
            let modified = Date(timeIntervalSince1970: TimeInterval(1_780_000_000 - index * 259_200))
            try fm.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
            if mb < 100 { try fm.copyItem(at: file, to: copies.appendingPathComponent(file.lastPathComponent)) }
        }
    }
}
#endif
