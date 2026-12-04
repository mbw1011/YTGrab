import Foundation

enum TaskStatus: Equatable {
    case waiting
    case downloading
    case processing(String)
    case finished
    case failed(String)
    case cancelled
}

/// 队列中的一个下载任务
final class DownloadTask: ObservableObject, Identifiable {
    let id = UUID()
    let url: String
    let options: DownloadOptions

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

    init(url: String, options: DownloadOptions) {
        self.url = url
        self.options = options
        self.title = url
    }

    var isActive: Bool {
        switch status {
        case .downloading, .processing: return true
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
        case .processing(let message):
            return itemInfo.isEmpty ? message : itemInfo + " · " + message
        case .finished:
            return filePaths.count > 1 ? "完成（\(filePaths.count) 个文件）" : "完成"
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

    private static func clean(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t == "NA" || t.contains("Unknown") || t == "None" { return "" }
        return t
    }
}
