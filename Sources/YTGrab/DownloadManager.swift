import Foundation
import AppKit
import Combine

/// 任务队列：下载和转换格式共用，一次执行一个，按顺序进行
final class DownloadManager: ObservableObject {
    @Published var tasks: [DownloadTask] = []
    @Published var options: DownloadOptions {
        didSet { DownloadManager.save(options, key: DownloadManager.optionsKey) }
    }
    @Published var convertOptions: ConvertOptions {
        didSet { DownloadManager.save(convertOptions, key: DownloadManager.convertOptionsKey) }
    }
    /// 界面上当前是「下载视频」还是「转换格式」
    @Published var mode: WorkMode = .download
    /// 已经选好、还没开始转换的文件
    @Published var convertFiles: [String] = []

    let deps: DependencyManager
    private var runner: ProcessRunner?
    private var current: DownloadTask?
    private var cancelRequested = false
    private var cancellables = Set<AnyCancellable>()
    private static let optionsKey = "downloadOptions.v1"
    private static let convertOptionsKey = "convertOptions.v1"

    init(deps: DependencyManager) {
        self.deps = deps
        options = DownloadManager.load(DownloadOptions.self, key: DownloadManager.optionsKey) ?? DownloadOptions()
        convertOptions = DownloadManager.load(ConvertOptions.self, key: DownloadManager.convertOptionsKey) ?? ConvertOptions()

        // 依赖装好后，自动开始等待中的任务（下载需要 yt-dlp，转换需要 ffmpeg）
        Publishers.Merge(deps.$ytdlpPath, deps.$ffmpegPath)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] path in
                if path != nil { self?.startNextIfNeeded() }
            }
            .store(in: &cancellables)

        // 退出 App 时停止正在进行的任务
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.runner?.terminate()
            // 转换到一半就退出：删掉没转完的文件
            if let task = self.current { self.removePartialOutput(of: task) }
        }
    }

    private static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private static func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    var hasActiveOrWaiting: Bool {
        tasks.contains { $0.status == .waiting || $0.isActive }
    }

    // MARK: - 队列操作

    /// 从文本中提取链接并加入队列，返回加入的数量
    @discardableResult
    func add(text: String) -> Int {
        let urls = ArgumentBuilder.extractURLs(from: text)
        for u in urls {
            tasks.append(DownloadTask(url: u, options: options))
        }
        startNextIfNeeded()
        updateBadge()
        return urls.count
    }

    func cancel(_ task: DownloadTask) {
        if task === current {
            cancelRequested = true
            task.status = .processing("正在取消…")
            runner?.cancel()
        } else if task.status == .waiting {
            task.status = .cancelled
            objectWillChange.send()
            updateBadge()
        }
    }

    func retry(_ task: DownloadTask) {
        guard task !== current else { return }
        task.reset()
        objectWillChange.send()
        startNextIfNeeded()
        updateBadge()
    }

    func remove(_ task: DownloadTask) {
        guard task !== current else { return }
        tasks.removeAll { $0 === task }
        updateBadge()
    }

    func clearFinished() {
        tasks.removeAll { $0.isDone }
        updateBadge()
    }

    func reveal(_ task: DownloadTask) {
        let existing = task.filePaths
            .filter { FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
        if !existing.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(existing)
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: task.outputDir))
        }
    }

    // MARK: - 转换格式

    /// 加入待转换列表（文件夹会展开为里面的音视频文件），返回新加入的数量
    @discardableResult
    func addConvertFiles(_ paths: [String]) -> Int {
        var added = 0
        for p in ConvertArguments.expandMediaFiles(paths) where !convertFiles.contains(p) {
            convertFiles.append(p)
            added += 1
        }
        return added
    }

    func removeConvertFile(_ path: String) {
        convertFiles.removeAll { $0 == path }
    }

    func clearConvertFiles() {
        convertFiles.removeAll()
    }

    /// 把待转换列表里的文件全部加入队列，返回加入的数量
    @discardableResult
    func startConverting() -> Int {
        let files = convertFiles
        for f in files {
            tasks.append(DownloadTask(convert: f, options: convertOptions))
        }
        convertFiles.removeAll()
        startNextIfNeeded()
        updateBadge()
        return files.count
    }

    /// 把一个已完成任务的文件送到「转换格式」页面
    func sendToConverter(_ task: DownloadTask) {
        let existing = task.filePaths.filter { FileManager.default.fileExists(atPath: $0) }
        guard !existing.isEmpty else {
            NSSound.beep()
            return
        }
        addConvertFiles(existing)
        mode = .convert
    }

    // MARK: - 执行

    /// 任务需要的命令行工具（没装好时返回 nil）
    private func tool(for task: DownloadTask) -> String? {
        switch task.job {
        case .download: return deps.ytdlpPath
        case .convert: return deps.ffmpegPath
        }
    }

    func startNextIfNeeded() {
        // 转换任务在读取文件信息时 runner 还是 nil，所以也要看 current
        guard runner == nil, current == nil else { return }
        // 缺少需要的工具时，任务保持“等待中”，装好后会自动开始
        guard let next = tasks.first(where: { $0.status == .waiting && tool(for: $0) != nil }) else {
            updateBadge()
            return
        }
        start(next)
    }

    private func start(_ task: DownloadTask) {
        task.reset()
        current = task
        cancelRequested = false

        switch task.job {
        case .download(let url, let o):
            guard let ytdlp = deps.ytdlpPath else {
                current = nil
                return
            }
            task.status = .downloading
            let args = ArgumentBuilder.arguments(url: url, options: o, ffmpegPath: deps.ffmpegPath)
            task.appendLog("$ yt-dlp " + args.map(ArgumentBuilder.shellQuote).joined(separator: " "))
            try? FileManager.default.createDirectory(atPath: o.outputDir, withIntermediateDirectories: true)
            launch(task, toolName: "yt-dlp", executable: ytdlp, arguments: args) { [weak task] line in
                task?.handle(line: line)
            }

        case .convert(let input, let o):
            guard let ffmpeg = deps.ffmpegPath else {
                current = nil
                return
            }
            task.status = .processing("正在读取文件信息…")
            guard FileManager.default.fileExists(atPath: input) else {
                failWithoutRunning(task, "找不到源文件，可能已被移动或删除")
                return
            }
            let dir = o.outputDir(for: input)
            do {
                try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            } catch {
                failWithoutRunning(task, "无法写入文件夹 \(dir)：\(error.localizedDescription)")
                return
            }
            // 先用 ffprobe 看看文件里有哪些音轨、字幕（在后台做，大文件或网络硬盘可能要一两秒）
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let info = ConvertArguments.probe(input, ffmpegPath: ffmpeg)
                let free = ConvertArguments.availableSpace(atPath: dir)
                DispatchQueue.main.async {
                    self?.launchConversion(task, input: input, options: o, dir: dir,
                                           ffmpeg: ffmpeg, info: info, freeSpace: free)
                }
            }
        }
        objectWillChange.send()
        updateBadge()
    }

    /// 读取完文件信息后，真正开始转换
    private func launchConversion(_ task: DownloadTask,
                                  input: String,
                                  options o: ConvertOptions,
                                  dir: String,
                                  ffmpeg: String,
                                  info: MediaInfo?,
                                  freeSpace: Int64?) {
        guard task === current, runner == nil else { return }

        // 读取文件信息期间点了取消
        if cancelRequested {
            cancelRequested = false
            current = nil
            task.status = .cancelled
            objectWillChange.send()
            startNextIfNeeded()
            updateBadge()
            return
        }

        // 只换封装：输出和原文件差不多大，空间不够就别白跑几十分钟
        if o.format.isRemux, let free = freeSpace,
           let size = info?.size ?? ConvertArguments.fileSize(input),
           free < size + 500_000_000 {
            failWithoutRunning(task, "磁盘空间不够：大约需要 \(ConvertArguments.formatBytes(size))，"
                               + "保存位置只剩 \(ConvertArguments.formatBytes(free))。可以换一个保存位置")
            return
        }

        task.status = .converting
        if let d = info?.duration, d > 0 { task.duration = d }
        let output = ConvertArguments.outputPath(for: input, in: dir, format: o.format)
        task.outputPath = output
        let args = ConvertArguments.arguments(input: input, output: output, options: o, info: info)
        task.appendLog("$ ffmpeg " + args.map(ArgumentBuilder.shellQuote).joined(separator: " "))
        if info == nil {
            task.appendLog("⚠️ 没能用 ffprobe 读取文件信息，改用保守的转换参数")
        }
        task.notes = ConvertArguments.notes(options: o, info: info)
        for note in task.notes { task.appendLog("ℹ️ " + note) }
        launch(task, toolName: "ffmpeg", executable: ffmpeg, arguments: args) { [weak task] line in
            task?.handleFFmpeg(line: line)
        }
        objectWillChange.send()
        updateBadge()
    }

    private func launch(_ task: DownloadTask,
                        toolName: String,
                        executable: String,
                        arguments: [String],
                        onLine: @escaping (String) -> Void) {
        let r = ProcessRunner(
            executable: executable,
            arguments: arguments,
            environment: ToolLocator.environment,
            onLine: onLine,
            onExit: { [weak self, weak task] code in
                self?.finish(task: task, code: code)
            }
        )
        runner = r
        do {
            try r.start()
        } catch {
            runner = nil
            failWithoutRunning(task, "无法启动 \(toolName)：\(error.localizedDescription)")
        }
    }

    /// 还没运行命令就失败了（找不到文件、无法启动等），接着处理下一个任务
    private func failWithoutRunning(_ task: DownloadTask, _ message: String) {
        current = nil
        task.status = .failed(message)
        task.appendLog("❌ " + message)
        objectWillChange.send()
        startNextIfNeeded()
    }

    private func finish(task: DownloadTask?, code: Int32) {
        runner = nil
        current = nil
        if let task = task {
            if cancelRequested {
                task.status = .cancelled
                removePartialOutput(of: task)
            } else if task.isConversion {
                // ffmpeg 有时退出码是 0 却没有生成文件（例如目标已存在），所以以文件是否存在为准
                if code == 0, let out = task.outputPath, FileManager.default.fileExists(atPath: out) {
                    task.filePaths = [out]
                    task.appendLog("✅ 已保存：\(out)")
                    task.progress = 1
                    task.status = .finished
                } else {
                    task.status = .failed(task.conversionFailureMessage(code: code))
                    removePartialOutput(of: task)
                }
            } else if code == 0 {
                task.progress = 1
                task.status = .finished
            } else {
                task.status = .failed(task.lastError ?? "yt-dlp 退出码 \(code)，点右侧日志按钮查看详情")
            }
        }
        cancelRequested = false
        objectWillChange.send()
        startNextIfNeeded()
        updateBadge()
    }

    /// 转换失败或取消时，删掉没转完的输出文件（文件名是这次新起的，不会误删已有文件）
    private func removePartialOutput(of task: DownloadTask) {
        guard task.isConversion, let out = task.outputPath else { return }
        if FileManager.default.fileExists(atPath: out) {
            try? FileManager.default.removeItem(atPath: out)
            task.appendLog("🗑 已删除未完成的文件：\(out)")
        }
        task.outputPath = nil
    }

    private func updateBadge() {
        let n = tasks.filter { $0.status == .waiting || $0.isActive }.count
        NSApp?.dockTile.badgeLabel = n > 0 ? "\(n)" : nil
    }
}
