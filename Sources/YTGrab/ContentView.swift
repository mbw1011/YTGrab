import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject var deps: DependencyManager
    @EnvironmentObject var manager: DownloadManager
    // 不用 @State：新版命令行工具里 @State 是宏，缺少对应插件会编译失败
    @StateObject private var inputModel = InputModel()

    var body: some View {
        VStack(spacing: 0) {
            if deps.checked && (!deps.missingRequired.isEmpty || !deps.missingRecommended.isEmpty) {
                DependencyBanner()
                    .padding([.horizontal, .top])
            }

            VStack(alignment: .leading, spacing: 12) {
                Picker("功能", selection: $manager.mode) {
                    ForEach(WorkMode.allCases) { m in
                        Text(m.title).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 240)
                .frame(maxWidth: .infinity)

                if manager.mode == .download {
                    inputSection
                    OptionsPanel()
                } else {
                    ConvertView()
                }
            }
            .padding()

            Divider()

            QueueView()
        }
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                if deps.isChecking {
                    ProgressView().controlSize(.small)
                } else if let v = deps.ytdlpVersion {
                    Text("yt-dlp \(v)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button {
                    deps.updateYtdlp()
                } label: {
                    Label("更新 yt-dlp", systemImage: "arrow.triangle.2.circlepath")
                }
                .help("更新 yt-dlp。网站改版导致下载失败时，先试试这个")
                .disabled(deps.ytdlpPath == nil || deps.isWorking)

                Button {
                    deps.refresh()
                } label: {
                    Label("重新检测", systemImage: "stethoscope")
                }
                .help("重新检测 yt-dlp、ffmpeg、deno 是否已安装")
                .disabled(deps.isChecking)
            }
        }
        .sheet(isPresented: $deps.showLog) {
            DependencyLogSheet()
                .environmentObject(deps)
        }
    }

    private var input: String {
        get { inputModel.text }
        nonmutating set { inputModel.text = newValue }
    }

    private var urlCount: Int {
        ArgumentBuilder.extractURLs(from: input).count
    }

    private var inputSection: some View {
        HStack(alignment: .top, spacing: 8) {
            TextField("粘贴视频链接（可以一次粘贴多个）", text: $inputModel.text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...5)
                .font(.body)
                .onSubmit(addInput)

            Button {
                pasteFromClipboard()
            } label: {
                Label("粘贴", systemImage: "doc.on.clipboard")
            }
            .help("把剪贴板里的链接粘贴到输入框")

            Button(action: addInput) {
                Label(urlCount > 1 ? "下载 \(urlCount) 个" : "下载", systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(urlCount == 0)
            .help("加入下载队列（⌘↩）")
        }
    }

    private func addInput() {
        let n = manager.add(text: input)
        if n > 0 {
            input = ""
        } else {
            NSSound.beep()
        }
    }

    private func pasteFromClipboard() {
        guard let s = NSPasteboard.general.string(forType: .string) else { return }
        input = input.isEmpty ? s : input + "\n" + s
    }
}

/// 输入框内容
final class InputModel: ObservableObject {
    @Published var text = ""
}

// MARK: - 下载选项

struct OptionsPanel: View {
    @EnvironmentObject var manager: DownloadManager

    var body: some View {
        let isAudio = manager.options.preset.isAudio
        let subsOn = manager.options.subtitlesEnabled && !isAudio

        GroupBox {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("格式")
                        .gridColumnAlignment(.trailing)
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("格式", selection: $manager.options.preset) {
                            ForEach(Preset.allCases) { p in
                                Text(p.title).tag(p)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 300)
                        Text(manager.options.preset.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                GridRow {
                    Text("最高分辨率")
                    Picker("最高分辨率", selection: $manager.options.resolution) {
                        ForEach(ResolutionLimit.allCases) { r in
                            Text(r.title).tag(r)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 110)
                    .disabled(isAudio)
                }

                GridRow {
                    Text("字幕")
                    HStack(spacing: 12) {
                        Toggle("下载字幕", isOn: $manager.options.subtitlesEnabled)
                        TextField("语言，如 zh-Hans,en", text: $manager.options.subtitleLangs)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 150)
                            .disabled(!subsOn)
                            .help("用逗号分隔。zh-Hans 简体中文，zh-Hant 繁体中文，en 英语，ja 日语；all 表示全部")
                        Toggle("包括自动生成", isOn: $manager.options.autoSubtitles)
                            .disabled(!subsOn)
                        Toggle("嵌入视频", isOn: $manager.options.embedSubtitles)
                            .disabled(!subsOn)
                            .help("勾选：字幕嵌入视频文件内；不勾选：另存为 .srt 文件（剪辑软件更好导入）")
                    }
                    .disabled(isAudio)
                }

                GridRow {
                    Text("播放列表")
                    HStack(spacing: 12) {
                        Toggle("下载整个列表", isOn: $manager.options.playlistEnabled)
                        TextField("集数，如 1:5 或 1,3,7（留空 = 全部）", text: $manager.options.playlistItems)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 250)
                            .disabled(!manager.options.playlistEnabled)
                    }
                }

                GridRow {
                    Text("保存到")
                    HStack(spacing: 8) {
                        Text((manager.options.outputDir as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(manager.options.outputDir)
                        Button("选择…", action: chooseFolder)
                        Button {
                            NSWorkspace.shared.open(URL(fileURLWithPath: manager.options.outputDir))
                        } label: {
                            Image(systemName: "folder")
                        }
                        .help("在 Finder 中打开")
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack {
                Text("下载选项")
                Text("（对之后添加的任务生效）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "选择"
        panel.directoryURL = URL(fileURLWithPath: manager.options.outputDir)
        if panel.runModal() == .OK, let url = panel.url {
            manager.options.outputDir = url.path
        }
    }
}

// MARK: - 依赖提示

struct DependencyBanner: View {
    @EnvironmentObject var deps: DependencyManager

    var body: some View {
        let required = deps.missingRequired
        let recommended = deps.missingRecommended
        let critical = !required.isEmpty

        HStack(alignment: .top, spacing: 12) {
            Image(systemName: critical ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .font(.title2)
                .foregroundStyle(critical ? Color.orange : Color.blue)

            VStack(alignment: .leading, spacing: 6) {
                if critical {
                    Text("缺少必需组件：\(required.joined(separator: "、"))")
                        .font(.headline)
                }
                if !recommended.isEmpty {
                    Text(critical
                         ? "另外建议安装 deno（下载 YouTube 需要）。"
                         : "建议安装 deno：新版 yt-dlp 下载 YouTube 需要它，否则可能缺少画质或下载失败。")
                        .font(critical ? Font.callout : Font.headline)
                }
                if deps.brewPath != nil {
                    Text("点右侧「一键安装」，会用 Homebrew 自动安装，大约需要 1–5 分钟。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text("没有检测到 Homebrew。请打开「终端」，粘贴下面的命令安装 Homebrew，装好后回到这里点「重新检测」。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text(DependencyManager.brewInstallCommand)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .textBackgroundColor)))
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 6) {
                if deps.brewPath != nil {
                    Button("一键安装") { deps.installMissing() }
                        .buttonStyle(.borderedProminent)
                        .disabled(deps.isWorking)
                } else {
                    Button("复制命令") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(DependencyManager.brewInstallCommand, forType: .string)
                    }
                    Button("打开终端") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
                    }
                }
                Button("重新检测") { deps.refresh() }
                    .disabled(deps.isChecking)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill((critical ? Color.orange : Color.blue).opacity(0.10))
        )
    }
}

struct DependencyLogSheet: View {
    @EnvironmentObject var deps: DependencyManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if deps.isWorking { ProgressView().controlSize(.small) }
                Text(deps.workTitle).font(.headline)
            }
            LogTextView(text: deps.log)
            HStack {
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(deps.isWorking)
            }
        }
        .padding()
        .frame(width: 640, height: 420)
    }
}

// MARK: - 日志视图

struct LogTextView: View {
    let text: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(text.isEmpty ? "（暂无日志）" : text)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    Color.clear
                        .frame(height: 1)
                        .id("bottom")
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: text) { _ in proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }
}
