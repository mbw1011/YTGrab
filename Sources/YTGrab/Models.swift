import Foundation

/// 下载预设
enum Preset: String, CaseIterable, Identifiable, Codable {
    case editMP4
    case best
    case bestMP4
    case audioMP3
    case audioM4A

    var id: String { rawValue }

    var title: String {
        switch self {
        case .editMP4: return "剪辑用 MP4（H.264，推荐）"
        case .best: return "最佳画质（原始格式）"
        case .bestMP4: return "最佳画质 → 转码为 MP4"
        case .audioMP3: return "仅音频 · MP3"
        case .audioM4A: return "仅音频 · M4A"
        }
    }

    var shortTitle: String {
        switch self {
        case .editMP4: return "剪辑用 MP4"
        case .best: return "最佳画质"
        case .bestMP4: return "最佳画质转 MP4"
        case .audioMP3: return "MP3"
        case .audioM4A: return "M4A"
        }
    }

    var detail: String {
        switch self {
        case .editMP4:
            return "优先 H.264 视频 + AAC 音频，合并为 MP4，剪辑软件可直接导入。YouTube 的 H.264 通常最高只有 1080p。"
        case .best:
            return "画质最高，但通常是 VP9/AV1 编码，文件可能是 WebM/MKV，部分剪辑软件无法导入。"
        case .bestMP4:
            return "先下载最高画质，再用 ffmpeg 转成 H.264 MP4（CRF 18，几乎无损），可以得到 4K H.264，但转码很慢。"
        case .audioMP3:
            return "提取音频并转成 MP3（最高质量）。"
        case .audioM4A:
            return "优先直接下载 M4A 音频，一般不需要转码，速度快。"
        }
    }

    var isAudio: Bool { self == .audioMP3 || self == .audioM4A }
}

/// 最高分辨率限制
enum ResolutionLimit: Int, CaseIterable, Identifiable, Codable {
    case unlimited = 0
    case p2160 = 2160
    case p1440 = 1440
    case p1080 = 1080
    case p720 = 720
    case p480 = 480

    var id: Int { rawValue }
    var title: String { self == .unlimited ? "不限" : "\(rawValue)p" }
}

/// 一次下载使用的全部选项（添加任务时会复制一份，之后修改不影响已添加的任务）
struct DownloadOptions: Codable, Equatable {
    var preset: Preset = .editMP4
    var resolution: ResolutionLimit = .unlimited
    var subtitlesEnabled: Bool = false
    var subtitleLangs: String = "zh-Hans,zh-Hant,en"
    var autoSubtitles: Bool = false
    var embedSubtitles: Bool = true
    var playlistEnabled: Bool = false
    var playlistItems: String = ""
    var outputDir: String = DownloadOptions.defaultOutputDir

    static var defaultOutputDir: String {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path
            ?? (NSHomeDirectory() + "/Downloads")
    }

    /// 任务列表里显示的一行简介
    var summary: String {
        var parts = [preset.shortTitle]
        if !preset.isAudio && resolution != .unlimited { parts.append("≤\(resolution.title)") }
        if !preset.isAudio && subtitlesEnabled { parts.append(embedSubtitles ? "嵌入字幕" : "字幕") }
        if playlistEnabled {
            let items = playlistItems.trimmingCharacters(in: .whitespaces)
            parts.append(items.isEmpty ? "整个列表" : "列表 \(items)")
        }
        return parts.joined(separator: " · ")
    }
}
