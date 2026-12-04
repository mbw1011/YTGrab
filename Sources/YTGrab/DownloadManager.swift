import Foundation
import AppKit
import Combine

/// 下载队列：一次下载一个，按顺序执行
final class DownloadManager: ObservableObject {
    @Published var tasks: [DownloadTask] = []
    @Published var options: DownloadOptions {
        didSet { saveOptions() }
    }

    let deps: DependencyManager
    private var runner: ProcessRunner?
    private var current: DownloadTask?
    private var cancelRequested = false
    private var cancellables = Set<AnyCancellable>()
    private static let optionsKey = "downloadOptions.v1"

    init(deps: DependencyManager) {
        self.deps = deps
        if let data = UserDefaults.standard.data(forKey: Self.optionsKey),
           let saved = try? JSONDecoder().decode(DownloadOptions.self, from: data) {
            options = saved
        } else {
            options = DownloadOptions()
        }

        // 依赖装好后，自动开始等待中的任务
        deps.$ytdlpPath
            .receive(on: DispatchQueue.main)
            .sink { [weak self] path in
                if path != nil { self?.startNextIfNeeded() }
            }
            .store(in: &cancellables)

        // 退出 App 时停止正在进行的下载
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.runner?.terminate()
        }
    }

    private func saveOptions() {
        if let data = try? JSONEncoder().encode(options) {
            UserDefaults.standard.set(data, forKey: Self.optionsKey)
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
            NSWorkspace.shared.open(URL(fileURLWithPath: task.options.outputDir))
        }
    }

    // MARK: - 执行

    func startNextIfNeeded() {
        guard runner == nil else { return }
        guard let next = tasks.first(where: { $0.status == .waiting }) else {
            updateBadge()
            return
        }
        // 缺少 yt-dlp 时先让任务保持“等待中”，装好后会自动开始
        guard let ytdlp = deps.ytdlpPath else { return }
        start(next, ytdlp: ytdlp)
    }

    private func start(_ task: DownloadTask, ytdlp: String) {
        task.reset()
        task.status = .downloading
        current = task
        cancelRequested = false

        let args = ArgumentBuilder.arguments(url: task.url, options: task.options, ffmpegPath: deps.ffmpegPath)
        task.appendLog("$ yt-dlp " + args.map(ArgumentBuilder.shellQuote).joined(separator: " "))
        try? FileManager.default.createDirectory(atPath: task.options.outputDir, withIntermediateDirectories: true)

        let r = ProcessRunner(
            executable: ytdlp,
            arguments: args,
            environment: ToolLocator.environment,
            onLine: { [weak task] line in
                task?.handle(line: line)
            },
            onExit: { [weak self, weak task] code in
                self?.finish(task: task, code: code)
            }
        )
        runner = r
        do {
            try r.start()
        } catch {
            runner = nil
            current = nil
            task.status = .failed("无法启动 yt-dlp：\(error.localizedDescription)")
            startNextIfNeeded()
        }
        objectWillChange.send()
        updateBadge()
    }

    private func finish(task: DownloadTask?, code: Int32) {
        runner = nil
        current = nil
        if let task = task {
            if cancelRequested {
                task.status = .cancelled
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

    private func updateBadge() {
        let n = tasks.filter { $0.status == .waiting || $0.isActive }.count
        NSApp?.dockTile.badgeLabel = n > 0 ? "\(n)" : nil
    }
}
