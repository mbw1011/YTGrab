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

// MARK: - 转换格式

/// 界面上当前的页面
enum WorkMode: String, CaseIterable, Identifiable {
    case download
    case convert

    var id: String { rawValue }

    var title: String {
        switch self {
        case .download: return "下载视频"
        case .convert: return "转换格式"
        }
    }
}

/// 转换的目标格式
enum ConvertFormat: String, CaseIterable, Identifiable, Codable {
    case mp4H264
    case mp4HEVC
    case movProRes
    case webm
    case remuxMP4
    case remuxMKV
    case gif
    case mp3
    case m4a
    case wav

    var id: String { rawValue }

    /// 菜单里分组显示
    static let encodeFormats: [ConvertFormat] = [.mp4H264, .mp4HEVC, .movProRes, .webm]
    static let remuxFormats: [ConvertFormat] = [.remuxMP4, .remuxMKV]
    static let imageFormats: [ConvertFormat] = [.gif]
    static let audioFormats: [ConvertFormat] = [.mp3, .m4a, .wav]

    var title: String {
        switch self {
        case .mp4H264: return "MP4 · H.264（兼容性最好，推荐）"
        case .mp4HEVC: return "MP4 · H.265/HEVC（体积更小）"
        case .movProRes: return "MOV · ProRes 422（剪辑最流畅）"
        case .webm: return "WebM · VP9（网页用）"
        case .remuxMP4: return "MP4 · 只换封装（不重新编码，很快）"
        case .remuxMKV: return "MKV · 只换封装（不重新编码，很快）"
        case .gif: return "GIF 动图"
        case .mp3: return "仅音频 · MP3"
        case .m4a: return "仅音频 · M4A（AAC）"
        case .wav: return "仅音频 · WAV（无损）"
        }
    }

    var shortTitle: String {
        switch self {
        case .mp4H264: return "MP4 (H.264)"
        case .mp4HEVC: return "MP4 (HEVC)"
        case .movProRes: return "ProRes"
        case .webm: return "WebM"
        case .remuxMP4: return "MP4（换封装）"
        case .remuxMKV: return "MKV（换封装）"
        case .gif: return "GIF"
        case .mp3: return "MP3"
        case .m4a: return "M4A"
        case .wav: return "WAV"
        }
    }

    var detail: String {
        switch self {
        case .mp4H264:
            return "重新编码为 H.264 + AAC 的 MP4，所有剪辑软件、播放器和手机都能用。适合把 WebM/MKV 转成剪辑软件能导入的格式。"
        case .mp4HEVC:
            return "重新编码为 H.265，画质相同时体积约为 H.264 的一半，Mac 和 iPhone 可以直接播放；转码比 H.264 慢，部分旧设备和软件不支持。"
        case .movProRes:
            return "Apple ProRes 422，剪辑时拖动最流畅，适合 Final Cut、达芬奇。文件非常大（1080p 每分钟约 1 GB 以上）。"
        case .webm:
            return "VP9 视频 + Opus 音频，适合放到网页上。编码比较慢。"
        case .remuxMP4:
            return "视频不重新编码，只装进 MP4，很快、画质不变。TrueHD、DTS 等 MP4 / 苹果设备不支持的音轨会转成 AAC，图形字幕会跳过。原视频是 VP9/AV1 时剪辑软件可能仍无法导入，请改用「MP4 · H.264」。"
        case .remuxMKV:
            return "不重新编码，只换成 MKV，很快、画质不变。所有音轨和字幕（包括蓝光的图形字幕）都会保留。"
        case .gif:
            return "转成 GIF 动图。「质量」决定帧率（20 / 15 / 10 帧每秒）；分辨率选「不限」时按 480p 输出。GIF 体积很大，建议只转短视频。"
        case .mp3:
            return "提取音频并转成 MP3（高质量约 245 kbps）。"
        case .m4a:
            return "提取音频并转成 AAC（M4A），Apple 设备兼容性最好。"
        case .wav:
            return "提取音频为无损 WAV（16 位），适合音频编辑，体积较大。"
        }
    }

    var fileExtension: String {
        switch self {
        case .mp4H264, .mp4HEVC, .remuxMP4: return "mp4"
        case .movProRes: return "mov"
        case .webm: return "webm"
        case .remuxMKV: return "mkv"
        case .gif: return "gif"
        case .mp3: return "mp3"
        case .m4a: return "m4a"
        case .wav: return "wav"
        }
    }

    var isAudio: Bool { self == .mp3 || self == .m4a || self == .wav }
    var isRemux: Bool { self == .remuxMP4 || self == .remuxMKV }
    /// 「质量」选项是否有效
    var hasQuality: Bool { !isRemux && self != .wav }
    /// 「最高分辨率」选项是否有效
    var hasResolution: Bool { !isRemux && !isAudio }
}

/// 转换质量（对应不同的 CRF / 码率）
enum ConvertQuality: String, CaseIterable, Identifiable, Codable {
    case high
    case balanced
    case small

    var id: String { rawValue }

    var title: String {
        switch self {
        case .high: return "高质量"
        case .balanced: return "均衡"
        case .small: return "小体积"
        }
    }
}

/// 一次转换使用的全部选项（添加任务时会复制一份）
struct ConvertOptions: Codable, Equatable {
    var format: ConvertFormat = .mp4H264
    var quality: ConvertQuality = .balanced
    var resolution: ResolutionLimit = .unlimited
    /// true：保存在原文件所在的文件夹；false：保存到 outputDir
    var saveNextToSource: Bool = true
    var outputDir: String = DownloadOptions.defaultOutputDir

    /// 转换结果保存到哪个文件夹
    func outputDir(for input: String) -> String {
        saveNextToSource ? (input as NSString).deletingLastPathComponent : outputDir
    }

    /// 任务列表里显示的一行简介
    var summary: String {
        var parts = ["转为 " + format.shortTitle]
        if format.hasQuality { parts.append(quality.title) }
        if format.hasResolution {
            if resolution != .unlimited {
                parts.append("≤\(resolution.title)")
            } else if format == .gif {
                parts.append("≤480p")
            }
        }
        return parts.joined(separator: " · ")
    }
}
