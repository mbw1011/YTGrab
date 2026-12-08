import Foundation

enum TaskStatus: Equatable {
    case waiting
    case downloading
    case converting
    case processing(String)
    case finished
    case failed(String)
    case cancelled
}

/// 任务要做的事：下载一个链接，或者把一个本地文件转换成别的格式
enum TaskJob {
    case download(url: String, options: DownloadOptions)
    case convert(input: String, options: ConvertOptions)
}

/// 队列中的一个任务（下载或转换格式）
final class DownloadTask: ObservableObject, Identifiable {
    let id = UUID()
    let job: TaskJob

    @Published var title: String
    @Published var status: TaskStatus = .waiting
    @Published var progress: Double = 0
    @Published var speed = ""
    @Published var eta = ""
    @Published var itemInfo = ""
    @Published var filePaths: [String] = []
    @Published var log: [String] = []
    @Published var showLog = false
    var lastError: String?

    // 以下仅用于转换任务
    /// 本次转换的输出文件。失败或取消时会删掉这个半成品
    var outputPath: String?
    /// 源文件时长（秒），从 ffmpeg 输出中读取；读不到时进度条显示为不确定
    @Published var duration: Double?
    /// 已经转换到的时间点，例如 "01:23"
    @Published var processedTime = ""
    private var speedFactor: Double?
    /// ffmpeg 报告目标文件已存在（用了 -n，不会覆盖）
    private var alreadyExists = false
    /// ffmpeg 输出的错误行。最具体的原因常常在前面，最后一行反而比较笼统
    private var errorLines: [String] = []
    /// 转换时需要告诉用户的事（例如跳过了图形字幕），完成后显示在状态里
    var notes: [String] = []

    init(url: String, options: DownloadOptions) {
        self.job = .download(url: url, options: options)
        self.title = url
    }

    init(convert input: String, options: ConvertOptions) {
        self.job = .convert(input: input, options: options)
        self.title = (input as NSString).lastPathComponent
    }

    var isConversion: Bool {
        if case .convert = job { return true }
        return false
    }

    /// 下载任务是链接，转换任务是源文件路径
    var source: String {
        switch job {
        case .download(let url, _): return url
        case .convert(let input, _): return input
        }
    }

    /// 任务列表里显示的一行简介
    var summary: String {
        switch job {
        case .download(_, let o): return o.summary
        case .convert(_, let o): return o.summary
        }
    }

    /// 保存结果的文件夹
    var outputDir: String {
        switch job {
        case .download(_, let o): return o.outputDir
        case .convert(let input, let o): return o.outputDir(for: input)
        }
    }

    var isActive: Bool {
        switch status {
        case .downloading, .converting, .processing: return true
        default: return false
        }
    }

    var isDone: Bool {
        switch status {
        case .finished, .cancelled: return true
        default: return false
        }
    }

    func reset() {
        status = .waiting
        progress = 0
        speed = ""
        eta = ""
        itemInfo = ""
        filePaths = []
        lastError = nil
        log.removeAll()
        outputPath = nil
        duration = nil
        processedTime = ""
        speedFactor = nil
        alreadyExists = false
        errorLines = []
        notes = []
    }

    var statusText: String {
        switch status {
        case .waiting:
            return "等待中"
        case .downloading:
            var s = "下载中 \(Int((progress * 100).rounded()))%"
            if !speed.isEmpty { s += " · \(speed)" }
            if !eta.isEmpty { s += " · 剩余 \(eta)" }
            if !itemInfo.isEmpty { s = itemInfo + " · " + s }
            return s
        case .converting:
            var s: String
            if duration != nil {
                s = "转换中 \(Int((progress * 100).rounded()))%"
            } else {
                s = processedTime.isEmpty ? "转换中…" : "转换中 · 已处理 \(processedTime)"
            }
            if !speed.isEmpty { s += " · \(speed)" }
            if !eta.isEmpty { s += " · 剩余 \(eta)" }
            return s
        case .processing(let message):
            return itemInfo.isEmpty ? message : itemInfo + " · " + message
        case .finished:
            var s = filePaths.count > 1 ? "完成（\(filePaths.count) 个文件）" : "完成"
            if !notes.isEmpty { s += " · " + notes.joined(separator: "；") }
            return s
        case .failed(let error):
            return "失败：\(error)"
        case .cancelled:
            return "已取消"
        }
    }

    func appendLog(_ line: String) {
        log.append(line)
        if log.count > 600 { log.removeFirst(log.count - 600) }
    }

    /// 解析 yt-dlp 输出的一行
    func handle(line: String) {
        if line.hasPrefix(ArgumentBuilder.progressPrefix) {
            let parts = line
                .dropFirst(ArgumentBuilder.progressPrefix.count)
                .split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count >= 1, let v = Double(parts[0].replacingOccurrences(of: "%", with: "")) {
                progress = min(max(v / 100, 0), 1)
            }
            if parts.count >= 2 { speed = Self.clean(parts[1]) }
            if parts.count >= 3 { eta = Self.clean(parts[2]) }
            if parts.count >= 4 {
                let t = Self.clean(parts[3])
                if !t.isEmpty { title = t }
            }
            status = .downloading
            return
        }

        if line.hasPrefix(ArgumentBuilder.filePrefix) {
            let path = String(line.dropFirst(ArgumentBuilder.filePrefix.count))
            if !path.isEmpty && !filePaths.contains(path) { filePaths.append(path) }
            appendLog("✅ 已保存：\(path)")
            return
        }

        appendLog(line)

        if line.hasPrefix("ERROR:") {
            lastError = String(line.dropFirst("ERROR:".count)).trimmingCharacters(in: .whitespaces)
        } else if line.hasPrefix("[Merger]") {
            status = .processing("正在合并音视频…")
        } else if line.hasPrefix("[VideoConvertor]") {
            status = .processing("正在转码为 H.264 MP4（比较慢，请耐心等待）…")
        } else if line.hasPrefix("[ExtractAudio]") {
            status = .processing("正在提取音频…")
        } else if line.hasPrefix("[EmbedSubtitle]") {
            status = .processing("正在嵌入字幕…")
        } else if line.hasPrefix("[SubtitlesConvertor]") {
            status = .processing("正在转换字幕…")
        } else if line.hasPrefix("[download] Downloading item ") || line.hasPrefix("[download] Downloading video ") {
            // 例如：[download] Downloading item 3 of 10
            let rest = line
                .replacingOccurrences(of: "[download] Downloading item ", with: "")
                .replacingOccurrences(of: "[download] Downloading video ", with: "")
            let comps = rest.components(separatedBy: " of ")
            if comps.count == 2 {
                itemInfo = "第 \(comps[0]) / \(comps[1].trimmingCharacters(in: .whitespaces)) 个"
            }
        } else if line.contains("has already been downloaded") {
            progress = 1
        }
    }

    // MARK: - ffmpeg（转换格式）

    /// 解析 ffmpeg 输出的一行。-progress 的 key=value 行用来更新进度，不写进日志
    func handleFFmpeg(line: String) {
        if let field = ConvertArguments.progressField(line) {
            switch field.key {
            case "out_time_us":
                // 刚开始时可能是 N/A 或负数
                if let us = Double(field.value), us >= 0 { updateConversion(done: us / 1_000_000) }
            case "speed":
                // 例如 "2.5x"，刚开始时是 "N/A"
                let v = Double(field.value.replacingOccurrences(of: "x", with: "").trimmingCharacters(in: .whitespaces))
                if let v = v, v > 0 {
                    speedFactor = v
                    speed = String(format: "%.1f 倍速", v)
                } else {
                    speedFactor = nil
                    speed = ""
                }
            case "progress":
                if field.value == "end" {
                    if duration != nil { progress = 1 }
                    eta = ""
                }
            default:
                break
            }
            return
        }

        appendLog(line)
        let trimmed = line.trimmingCharacters(in: .whitespaces)

        // 第一个 Duration 是源文件的时长
        if duration == nil, trimmed.hasPrefix("Duration:"),
           let d = ConvertArguments.parseDuration(trimmed), d > 0 {
            duration = d
        }

        let lower = trimmed.lowercased()
        if lower.contains("already exists") {
            // 用了 -n：目标文件已存在时 ffmpeg 直接退出。那个文件不是这次生成的，不能删
            outputPath = nil
            alreadyExists = true
        }
        if Self.looksLikeFFmpegError(lower) {
            lastError = trimmed
            errorLines.append(trimmed)
            if errorLines.count > 30 { errorLines.removeFirst() }
        }
    }

    private func updateConversion(done: Double) {
        processedTime = ConvertArguments.formatClock(done)
        guard let total = duration, total > 0 else { return }
        progress = min(max(done / total, 0), 1)
        if let sp = speedFactor, sp > 0 {
            eta = ConvertArguments.formatClock(max(total - done, 0) / sp)
        } else {
            eta = ""
        }
    }

    private static func looksLikeFFmpegError(_ lower: String) -> Bool {
        let keys = ["error", "invalid", "unknown encoder", "not supported", "no such file",
                    "could not", "not found", "does not contain any stream", "already exists",
                    "permission denied", "operation not permitted", "no space left",
                    "moov atom not found", "no decoder found", "decoder not found", "file too large",
                    "experimental"]
        return keys.contains { lower.contains($0) }
    }

    /// 转换失败时显示的原因
    func conversionFailureMessage(code: Int32) -> String {
        if alreadyExists {
            return "保存位置已有同名文件，点「重试」会自动换一个文件名"
        }
        for e in errorLines {
            let l = e.lowercased()
            if l.contains("unknown encoder") || l.contains("encoder not found") {
                return "当前的 ffmpeg 不支持这个编码，请换一种格式（\(e)）"
            }
            if l.contains("could not find tag for codec") || l.contains("not currently supported in container")
                || (l.contains("experimental") && l.contains("mp4")) {
                return "原视频的编码不能直接放进这个格式，请改用需要重新编码的格式，如「MP4 · H.264」"
            }
            if l.contains("no space left") {
                return "磁盘空间不足"
            }
            if l.contains("permission denied") || l.contains("operation not permitted") {
                return "没有权限读取源文件或写入保存位置（外置硬盘请在「系统设置 › 隐私与安全性 › 文件与文件夹」里允许 YTGrab）"
            }
            if l.contains("file too large") {
                return "保存位置的磁盘是 FAT32 格式，存不了 4 GB 以上的文件，请换一个保存位置"
            }
            if l.contains("moov atom not found") {
                return "源文件不完整或已损坏（录制或下载可能中断了）"
            }
            if l.contains("no decoder found") || l.contains("decoder not found") {
                return "ffmpeg 无法解码这个视频（例如 ProRes RAW、BRAW 等相机 RAW 格式）"
            }
            if l.contains("does not contain any stream") {
                return "源文件里没有能转成这个格式的内容（例如对纯音频文件选了视频或 GIF）"
            }
        }
        guard let e = lastError else {
            return code == 0
                ? "没有生成输出文件，点右侧日志按钮查看详情"
                : "ffmpeg 退出码 \(code)，点右侧日志按钮查看详情"
        }
        return e
    }

    private static func clean(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t == "NA" || t.contains("Unknown") || t == "None" { return "" }
        return t
    }
}
