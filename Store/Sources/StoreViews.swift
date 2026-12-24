import AppKit
import SwiftUI

struct StoreResults: View {
    @Bindable var session: StoreSession
    let result: StoreScanResult

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "folder.fill").font(.title).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(result.root.lastPathComponent).font(.title3.bold())
                        .lineLimit(1).truncationMode(.middle).help(result.root.path)
                    Text(ByteFormat.string(result.tree.size) + "  ·  " +
                         storeText("\(result.tree.fileCount) 个文件", "Files · \(result.tree.fileCount)"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Picker(storeText("查看结果", "Results"), selection: $session.pane) {
                    Text(StorePane.space.title).tag(StorePane.space)
                    Text("\(StorePane.large.title)  \(result.largeFiles.count)").tag(StorePane.large)
                    Text("\(StorePane.duplicates.title)  \(result.duplicates.count)").tag(StorePane.duplicates)
                }.labelsHidden().pickerStyle(.segmented).fixedSize().controlSize(.large)
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
            Divider()
            switch session.pane {
            case .space: SpaceBrowser(root: result.tree)
            case .large: fileList(duplicates: false)
            case .duplicates: fileList(duplicates: true)
            }
            if result.skippedCount > 0 {
                let count = result.skippedCount
                Divider()
                Label(storeText("有 \(count) 项未纳入分析", "\(count) items excluded from analysis"),
                      systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 8)
            }
        }
    }

    @ViewBuilder private func fileList(duplicates: Bool) -> some View {
        let hint = duplicates
            ? storeText("按内容分组，仅比较至少 1 MB 的文件。每组至少保留一份。各行显示磁盘占用。",
                        "Files of at least 1 MB are grouped by content. Keep one copy or more. Rows show size on disk.")
            : storeText("按磁盘占用排序，列出至少 100 MB 的文件。", "Files using at least 100 MB on disk, largest first.")
        if duplicates ? result.duplicates.isEmpty : result.largeFiles.isEmpty {
            ContentUnavailableView(duplicates ? storeText("没有找到重复文件", "No duplicate files")
                                              : storeText("没有找到大文件", "No large files"),
                                   systemImage: duplicates ? "doc.on.doc" : "doc.text.magnifyingglass",
                                   description: Text(hint))
        } else {
            Text(hint).font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 10)
            Divider()
            List {
                if duplicates {
                    ForEach(result.duplicates) { group in
                        Section {
                            ForEach(group.files) { file in
                                row(file.path, modified: file.modificationDate, symbol: group.kind.symbol)
                            }
                        } header: {
                            HStack {
                                Label(group.files.first?.name ?? "", systemImage: "doc.on.doc")
                                    .lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(storeText("文件大小 ", "File size ") + "\(group.files.count) × \(ByteFormat.string(group.size))").monospacedDigit()
                            }
                        }
                    }
                } else {
                    ForEach(result.largeFiles) { file in
                        row(file.path, modified: file.modificationDate, symbol: file.kind.symbol)
                    }
                }
            }.listStyle(.inset).id(duplicates)
        }
    }

    private func row(_ path: String, modified: Date, symbol: String) -> some View {
        let file = URL(fileURLWithPath: path, isDirectory: false)
        let directory = file.deletingLastPathComponent().path
        let relative = result.root.lastPathComponent + directory.dropFirst(result.root.path.count)
        let locked = session.mustKeep(path)
        return HStack(spacing: 12) {
            Toggle(isOn: Binding(get: { session.selected[path] != nil },
                                 set: { session.setSelected($0, path: path) })) {
                HStack(spacing: 12) {
                    Image(systemName: symbol).font(.title2).frame(width: 24).foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(file.lastPathComponent).fontWeight(.medium)
                        Text(relative).font(.callout).foregroundStyle(.secondary)
                    }.lineLimit(1).truncationMode(.middle).help(path)
                }
            }.toggleStyle(.checkbox).disabled(locked)
            Spacer(minLength: 0)
            if locked {
                Label(storeText("保留", "Keep"), systemImage: "lock").foregroundStyle(.secondary)
                    .help(storeText("每组至少保留一份，取消另一项的勾选后即可更换。", "Deselect another copy to keep that one instead."))
            }
            VStack(alignment: .trailing, spacing: 3) {
                Text(result.allocatedBytes(for: path).map { ByteFormat.string($0) } ?? "—").monospacedDigit().fontWeight(.medium)
                Text(modified, style: .date).font(.caption).foregroundStyle(.secondary)
            }.fixedSize()
            Button(storeText("在访达中显示", "Reveal in Finder"), systemImage: "magnifyingglass") {
                reveal(path)
            }.buttonStyle(.borderless).labelStyle(.iconOnly).help(storeText("在访达中显示", "Reveal in Finder"))
        }
        .padding(.horizontal, 6).padding(.vertical, 7)
    }
}

private func reveal(_ path: String) {
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
}

private struct SpaceBrowser: View {
    let root: FSNode
    @State private var opened: FSNode?
    private var node: FSNode { opened ?? root }

    private func visit(_ child: FSNode) {
        if child.isContainer { opened = child }
        else if child.kind == .file { reveal(child.path) }
    }

    private func label(_ item: FSNode) -> String {
        if item.kind == .aggregate {
            return storeText("其余 \(item.fileCount) 个文件", "Other files (\(item.fileCount))")
        }
        return item.parent == nil ? URL(fileURLWithPath: item.name).lastPathComponent : item.name
    }

    private static let colors: [Color] = [.blue, .teal, .indigo, .orange, .purple, .green, .pink, .cyan]
    private func tint(_ index: Int) -> Color {
        Self.colors[index % Self.colors.count]
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button(storeText("上一级", "Go Up"), systemImage: "chevron.left") { opened = node.parent }
                    .labelStyle(.iconOnly).disabled(node.parent == nil).keyboardShortcut(.upArrow, modifiers: .command)
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(node.lineage) { item in
                            if item.parent != nil { Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary) }
                            Button(label(item)) { opened = item }
                                .buttonStyle(.plain).fontWeight(item === node ? .semibold : .regular)
                                .foregroundStyle(item === node ? Color.primary : .secondary)
                                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 200).help(item.path)
                        }
                    }
                }.scrollIndicators(.hidden).defaultScrollAnchor(.trailing).id(node.id)
                Spacer()
                Text(ByteFormat.string(node.size)).fontWeight(.semibold).monospacedDigit().fixedSize()
                Button(storeText("在访达中显示", "Reveal in Finder"), systemImage: "arrow.up.forward.square") {
                    reveal(node.path)
                }.buttonStyle(.borderless).labelStyle(.iconOnly).help(storeText("在访达中显示", "Reveal in Finder"))
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            Divider()
            if node.children.isEmpty {
                ContentUnavailableView(storeText("这个目录中没有可显示的文件", "No visible files in this folder"),
                                       systemImage: "folder")
            } else {
                HStack(spacing: 0) {
                    List(node.children.indices, id: \.self) { index in
                        let child = node.children[index]
                        Button { visit(child) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: child.isContainer ? "folder.fill" : child.kind == .file ? "doc.fill" : "ellipsis.circle.fill")
                                    .foregroundStyle(tint(index)).frame(width: 20)
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(label(child)).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        Text(ByteFormat.string(child.size)).font(.callout).monospacedDigit().fixedSize()
                                    }
                                    GeometryReader { proxy in
                                        let ratio = Double(child.size) / Double(max(node.size, 1))
                                        Capsule().fill(tint(index)).frame(width: proxy.size.width * min(1, ratio))
                                    }.frame(height: 3).background(.quaternary, in: Capsule())
                                }
                                Image(systemName: child.isContainer ? "chevron.right" : "magnifyingglass")
                                    .font(.caption).foregroundStyle(.secondary).opacity(child.kind == .aggregate ? 0 : 1)
                            }.contentShape(Rectangle()).padding(.vertical, 7)
                        }
                        .buttonStyle(.plain)
                        .disabled(child.kind == .aggregate)
                        .help(child.kind == .aggregate ? label(child) : child.path)
                    }
                    .listStyle(.inset).frame(minWidth: 300, idealWidth: 380, maxWidth: 420).id(node.id)
                    Divider()
                    if node.size > 0 {
                        chart.padding(14)
                    } else {
                        ContentUnavailableView(storeText("未占用磁盘空间", "No space used on disk"), systemImage: "internaldrive")
                    }
                }
            }
        }
    }

    // Keep every child in the list but bound how many interactive tiles are drawn.
    private var chart: some View {
        let children = node.children.prefix(24)
        var sizes = children.map { Double($0.size) }
        let rest = Double(node.size) - sizes.reduce(0, +)
        if rest > 0 { sizes.append(rest) }
        return GeometryReader { proxy in
            let rects = Treemap.layout(values: sizes, in: CGRect(origin: .zero, size: proxy.size))
            ForEach(rects.indices, id: \.self) { i in
                let rect = rects[i].insetBy(dx: 2, dy: 2)
                if rect.width > 6 && rect.height > 6 {
                    let child = i < children.count ? children[i] : nil
                    let title = child.map(label) ?? storeText("其他项目", "Other items")
                    let size = ByteFormat.string(Int64(sizes[i]))
                    let color = child == nil ? Color.gray : tint(i)
                    Button {
                        if let child { visit(child) }
                    } label: {
                        RoundedRectangle(cornerRadius: min(10, min(rect.height, rect.width) / 4))
                            .fill(color.opacity(0.30).gradient)
                            .overlay(alignment: .topLeading) {
                                if rect.width > 56 && rect.height > 30 {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(title).fontWeight(.semibold).truncationMode(.middle)
                                        if rect.height > 52 { Text(size).font(.callout).monospacedDigit() }
                                    }
                                    .lineLimit(1).padding(.horizontal, 10).padding(.top, 8)
                                }
                            }
                            .frame(width: rect.width, height: rect.height)
                    }
                    .buttonStyle(.plain).disabled(child == nil || child?.kind == .aggregate)
                    .accessibilityLabel(title + " · " + size)
                    .help(title + " · " + size)
                    .position(x: rect.midX, y: rect.midY)
                }
            }
        }
    }
}

struct StoreFileReview: View {
    let paths: [String]
    let failures: [String: String]?
    let confirm: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(confirm == nil ? storeText("未移动的文件", "Files not moved")
                 : storeText("将 \(paths.count) 个文件移到废纸篓？", "Move \(paths.count) files to Trash?"))
                .font(.title2.bold())
            if confirm != nil {
                Text(storeText("请核对完整路径。移动后，可在访达的废纸篓里放回原处。", "Check each path. You can put files back from the Finder Trash."))
                    .foregroundStyle(.secondary)
            }
            List(paths, id: \.self) { path in
                VStack(alignment: .leading, spacing: 4) {
                    Text(path).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    if let reason = failures?[path] {
                        Text(reason).font(.callout).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 5)
            }.listStyle(.bordered)
            HStack {
                Spacer()
                if let confirm {
                    Button(storeText("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(storeText("移到废纸篓", "Move to Trash"), role: .destructive, action: confirm)
                } else {
                    Button(storeText("完成", "Done")) { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }.padding(24).frame(width: 550, height: 380)
    }
}
