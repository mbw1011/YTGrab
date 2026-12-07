import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 「转换格式」页面：选择本地文件 + 转换选项
struct ConvertView: View {
    @EnvironmentObject var manager: DownloadManager

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            fileSection
            ConvertOptionsPanel()
        }
    }

    private var fileCount: Int { manager.convertFiles.count }

    private var fileSection: some View {
        HStack(alignment: .top, spacing: 8) {
            ConvertDropZone()

            VStack(alignment: .leading, spacing: 8) {
                Button(action: chooseFiles) {
                    Label("选择文件…", systemImage: "plus")
                }
                .help("选择要转换的视频或音频文件（可以多选，也可以选文件夹）")

                Button {
                    manager.clearConvertFiles()
                } label: {
                    Label("清空", systemImage: "xmark")
                }
                .disabled(fileCount == 0)
                .help("清空待转换列表")
            }

            Button(action: startConverting) {
                Label(fileCount > 1 ? "转换 \(fileCount) 个" : "转换",
                      systemImage: "arrow.triangle.2.circlepath.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(fileCount == 0)
            .help("加入任务队列（⌘↩）")
        }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.prompt = "添加"
        panel.message = "选择要转换的视频或音频文件。选文件夹会添加里面所有的音视频文件。"
        panel.directoryURL = URL(fileURLWithPath: manager.options.outputDir)
        if panel.runModal() == .OK {
            let added = manager.addConvertFiles(panel.urls.map { $0.path })
            if added == 0 { NSSound.beep() }
        }
    }

    private func startConverting() {
        if manager.startConverting() == 0 { NSSound.beep() }
    }
}

/// 拖放高亮状态（不用 @State，原因见 ContentView）
final class DropState: ObservableObject {
    @Published var isTargeted = false
}

/// 文件拖放区 + 待转换文件列表
struct ConvertDropZone: View {
    @EnvironmentObject var manager: DownloadManager
    @StateObject private var drop = DropState()

    var body: some View {
        let targeted = drop.isTargeted
        let empty = manager.convertFiles.isEmpty

        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(targeted ? Color.accentColor.opacity(0.10) : Color(nsColor: .textBackgroundColor))
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(targeted ? Color.accentColor : Color.secondary.opacity(0.35),
                              style: StrokeStyle(lineWidth: targeted ? 2 : 1, dash: empty ? [5, 4] : []))

            if empty {
                placeholder
            } else {
                fileList
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 104)
        .onDrop(of: [UTType.fileURL], isTargeted: $drop.isTargeted, perform: handleDrop)
    }

    private var placeholder: some View {
        VStack(spacing: 6) {
            Image(systemName: "film")
                .font(.system(size: 24))
                .foregroundStyle(.tertiary)
            Text("把视频或音频文件拖到这里，或者点「选择文件…」")
                .foregroundStyle(.secondary)
            Text("原文件不会被修改，转换结果会另存为新文件")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(8)
    }

    private var fileList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(manager.convertFiles, id: \.self) { path in
                    HStack(spacing: 6) {
                        Image(systemName: "doc")
                            .foregroundStyle(.secondary)
                        Text((path as NSString).lastPathComponent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(path)
                        Spacer(minLength: 4)
                        Button {
                            manager.removeConvertFile(path)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("从列表中移除")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let manager = self.manager
        let type = UTType.fileURL.identifier
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(type) {
            accepted = true
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                var url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let u = item as? URL {
                    url = u
                }
                guard let fileURL = url, fileURL.isFileURL else { return }
                DispatchQueue.main.async {
                    _ = manager.addConvertFiles([fileURL.path])
                }
            }
        }
        return accepted
    }
}

// MARK: - 转换选项

struct ConvertOptionsPanel: View {
    @EnvironmentObject var manager: DownloadManager

    var body: some View {
        let format = manager.convertOptions.format

        GroupBox {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("目标格式")
                        .gridColumnAlignment(.trailing)
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("目标格式", selection: $manager.convertOptions.format) {
                            formatItems(ConvertFormat.encodeFormats)
                            Divider()
                            formatItems(ConvertFormat.remuxFormats)
                            Divider()
                            formatItems(ConvertFormat.imageFormats)
                            Divider()
                            formatItems(ConvertFormat.audioFormats)
                        }
                        .labelsHidden()
                        .frame(maxWidth: 300)
                        Text(format.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                GridRow {
                    Text("质量")
                    Picker("质量", selection: $manager.convertOptions.quality) {
                        ForEach(ConvertQuality.allCases) { q in
                            Text(q.title).tag(q)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 240)
                    .disabled(!format.hasQuality)
                }

                GridRow {
                    Text("最高分辨率")
                    Picker("最高分辨率", selection: $manager.convertOptions.resolution) {
                        ForEach(ResolutionLimit.allCases) { r in
                            Text(r.title).tag(r)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 110)
                    .disabled(!format.hasResolution)
                    .help("只缩小、不放大。按短边计算，竖屏视频也适用")
                }

                GridRow {
                    Text("保存到")
                    HStack(spacing: 8) {
                        Picker("保存到", selection: $manager.convertOptions.saveNextToSource) {
                            Text("原文件所在的文件夹").tag(true)
                            Text("指定文件夹").tag(false)
                        }
                        .labelsHidden()
                        .frame(width: 170)

                        if !manager.convertOptions.saveNextToSource {
                            Text((manager.convertOptions.outputDir as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(manager.convertOptions.outputDir)
                            Button("选择…", action: chooseFolder)
                            Button {
                                NSWorkspace.shared.open(URL(fileURLWithPath: manager.convertOptions.outputDir))
                            } label: {
                                Image(systemName: "folder")
                            }
                            .help("在 Finder 中打开")
                        }
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack {
                Text("转换选项")
                Text("（对之后添加的任务生效）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func formatItems(_ formats: [ConvertFormat]) -> some View {
        ForEach(formats) { f in
            Text(f.title).tag(f)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "选择"
        panel.directoryURL = URL(fileURLWithPath: manager.convertOptions.outputDir)
        if panel.runModal() == .OK, let url = panel.url {
            manager.convertOptions.outputDir = url.path
        }
    }
}
