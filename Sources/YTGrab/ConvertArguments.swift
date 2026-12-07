import Foundation

/// ffprobe 读到的源文件信息（读不到时为 nil，转换参数会退回保守的写法）
struct MediaInfo {
    struct Stream {
        let index: Int
        /// video / audio / subtitle / data / attachment
        let type: String
        let codec: String
        let channels: Int
        let pixFmt: String
        let colorTransfer: String
        /// 封面图（不是真正的视频）
        let isAttachedPic: Bool
        /// 默认轨道（例如默认音轨）
        let isDefault: Bool
    }

    var streams: [Stream] = []
    var duration: Double?
    var size: Int64?

    var mainVideo: Stream? { streams.first { $0.type == "video" && !$0.isAttachedPic } }
    var audio: [Stream] { streams.filter { $0.type == "audio" } }
    /// 只保留一条音轨时用哪条：标了「默认」的，没有就用第一条
    var preferredAudio: Stream? { audio.first { $0.isDefault } ?? audio.first }
    var subtitles: [Stream] { streams.filter { $0.type == "subtitle" } }
    var textSubtitles: [Stream] { subtitles.filter { ConvertArguments.textSubtitleCodecs.contains($0.codec) } }
    var bitmapSubtitles: [Stream] { subtitles.filter { ConvertArguments.bitmapSubtitleCodecs.contains($0.codec) } }
    /// PQ（HDR10 / 杜比视界）或 HLG
    var isHDR: Bool { ["smpte2084", "arib-std-b67"].contains(mainVideo?.colorTransfer ?? "") }
}

/// 把「转换格式」的选项翻译成 ffmpeg 命令行参数，以及转换用到的小工具
enum ConvertArguments {
    /// GIF 在「不限」分辨率时使用的短边上限
    static let gifDefaultLimit = 480

    /// 文字字幕：可以转成 MP4 的 mov_text 或 MKV 的 SRT
    static let textSubtitleCodecs: Set<String> = [
        "subrip", "srt", "ass", "ssa", "webvtt", "mov_text", "text", "microdvd", "subviewer",
        "subviewer1", "sami", "realtext", "mpl2", "vplayer", "jacosub", "pjs", "stl",
    ]
    /// 图形字幕（蓝光 PGS、DVD 等）：放不进 MP4，只能原样放进 MKV
    static let bitmapSubtitleCodecs: Set<String> = ["hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle", "xsub"]
    /// 只换封装为 MP4 时可以原样保留的音频；其他的（TrueHD、DTS、PCM 等）转成 AAC
    static let mp4FriendlyAudioCodecs: Set<String> = ["aac", "mp3", "ac3", "eac3", "alac", "flac", "opus"]

    static func arguments(input: String, output: String, options o: ConvertOptions, info: MediaInfo? = nil) -> [String] {
        var args: [String] = [
            "-hide_banner",
            "-nostdin",
            // 不覆盖已有文件（输出文件名已经避开了重名，这里再保险一次）
            "-n",
            // 进度以 key=value 的形式输出到 stdout，便于解析
            "-nostats",
            "-progress", "pipe:1",
            "-i", input,
        ]

        let q = o.quality
        let limit: Int? = o.resolution == .unlimited ? nil : o.resolution.rawValue
        let firstAudio = info?.preferredAudio
        let channels = firstAudio?.channels ?? 2

        /// 一路视频 + 默认音轨。读不到文件信息时不写 -map，交给 ffmpeg 自动挑选
        func mapMainStreams() {
            guard let info = info else { return }
            if let v = info.mainVideo { args += ["-map", "0:\(v.index)"] }
            if let a = firstAudio { args += ["-map", "0:\(a.index)"] }
        }

        /// 所有音轨都保留（多语言、导演评论等），每条按声道数单独设置 AAC 码率。
        /// copyIfPossible：MP4 能原样放下的就不重新编码
        func mapAllAudio(copyIfPossible: Bool) {
            guard let info = info else { return }
            for (i, a) in info.audio.enumerated() {
                args += ["-map", "0:\(a.index)"]
                if copyIfPossible && mp4FriendlyAudioCodecs.contains(a.codec) {
                    args += ["-c:a:\(i)", "copy"]
                    continue
                }
                let rate = a.channels > 2 ? pick(q, "448k", "384k", "256k") : pick(q, "192k", "160k", "128k")
                args += ["-c:a:\(i)", "aac", "-b:a:\(i)", rate]
                if a.channels > 6 { args += ["-ac:a:\(i)", "6"] }
            }
        }

        switch o.format {
        case .mp4H264, .mp4HEVC:
            if let v = info?.mainVideo { args += ["-map", "0:\(v.index)"] }
            mapAllAudio(copyIfPossible: false)
            // 只保留文字字幕。注意：读不到文件信息时不能写 -c:s，
            // 否则 ffmpeg 会强行选中图形字幕（蓝光 PGS）然后报错
            let textSubs = info?.textSubtitles ?? []
            for s in textSubs { args += ["-map", "0:\(s.index)"] }

            args += ["-vf", scaleFilter(maxShortSide: limit)]
            if o.format == .mp4H264 {
                args += ["-c:v", "libx264", "-crf", pick(q, "18", "23", "28"), "-preset", "medium", "-pix_fmt", "yuv420p"]
            } else {
                // HDR 源输出 10 位，保留 HDR；hvc1 标签：QuickTime、Final Cut、iPhone 才能识别
                let hdr = info?.isHDR ?? false
                args += ["-c:v", "libx265", "-crf", pick(q, "22", "26", "30"), "-preset", "medium",
                         "-pix_fmt", hdr ? "yuv420p10le" : "yuv420p", "-tag:v", "hvc1", "-x265-params", "log-level=error"]
                if hdr { args += ["-profile:v", "main10"] }
            }
            if info == nil { args += aacArguments(q, channels: channels) }
            if !textSubs.isEmpty { args += ["-c:s", "mov_text"] }
            args += ["-movflags", "+faststart"]

        case .movProRes:
            mapMainStreams()
            args += ["-vf", scaleFilter(maxShortSide: limit)]
            // profile：3 = 422 HQ，2 = 422，1 = 422 LT
            args += ["-c:v", "prores_ks", "-profile:v", pick(q, "3", "2", "1"),
                     "-pix_fmt", "yuv422p10le", "-vendor", "apl0"]
            args += ["-c:a", "pcm_s16le", "-sn"]

        case .webm:
            mapMainStreams()
            args += ["-vf", scaleFilter(maxShortSide: limit)]
            args += ["-c:v", "libvpx-vp9", "-crf", pick(q, "24", "31", "38"), "-b:v", "0",
                     "-row-mt", "1", "-deadline", "good", "-cpu-used", "4"]
            args += ["-c:a", "libopus", "-b:a", pick(q, "160k", "128k", "96k")]
            // Opus 编码器不接受很多环绕声布局（如蓝光的 7.1），网页用缩混成立体声
            if info == nil || channels > 2 { args += ["-ac", "2"] }
            args += ["-sn"]

        case .remuxMP4:
            if let info = info {
                if let v = info.mainVideo {
                    args += ["-map", "0:\(v.index)", "-c:v", "copy"]
                    if v.codec == "hevc" { args += ["-tag:v", "hvc1"] }
                }
                // 每条音轨单独决定：MP4 / 苹果设备支持的原样保留，其他的（TrueHD、DTS、PCM）转成 AAC
                mapAllAudio(copyIfPossible: true)
                let textSubs = info.textSubtitles
                for s in textSubs { args += ["-map", "0:\(s.index)"] }
                if !textSubs.isEmpty { args += ["-c:s", "mov_text"] }
            } else {
                // 不知道音轨是什么编码：视频照搬，音频一律转 AAC（TrueHD 等放不进 MP4）
                // V（大写）= 不含封面图的视频流
                args += ["-map", "0:V?", "-map", "0:a?", "-c:v", "copy", "-c:a", "aac", "-b:a", "384k", "-sn"]
            }
            args += ["-movflags", "+faststart"]

        case .remuxMKV:
            if let info = info {
                if let v = info.mainVideo { args += ["-map", "0:\(v.index)"] }
                for a in info.audio { args += ["-map", "0:\(a.index)"] }
                // 文字和图形字幕都可以放进 MKV；t = 附件（ASS 字幕用的字体）
                let subs = info.textSubtitles + info.bitmapSubtitles
                for s in subs { args += ["-map", "0:\(s.index)"] }
                args += ["-map", "0:t?", "-c", "copy"]
                // MP4 里的 mov_text 字幕不能原样放进 MKV，转成 SRT
                for (i, s) in subs.enumerated() where s.codec == "mov_text" {
                    args += ["-c:s:\(i)", "srt"]
                }
            } else {
                args += ["-map", "0:V?", "-map", "0:a?", "-c", "copy", "-sn"]
            }

        case .gif:
            if let v = info?.mainVideo { args += ["-map", "0:\(v.index)"] }
            let fps = pick(q, "20", "15", "10")
            let scale = scaleFilter(maxShortSide: limit ?? gifDefaultLimit) + ":flags=lanczos"
            // 先生成调色板再上色，颜色比直接转好很多
            args += ["-vf", "fps=\(fps),\(scale),split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=5"]
            args += ["-loop", "0", "-an", "-sn"]

        case .mp3:
            if let a = firstAudio { args += ["-map", "0:\(a.index)"] }
            args += ["-vn", "-sn", "-c:a", "libmp3lame", "-q:a", pick(q, "0", "2", "5"), "-id3v2_version", "3"]

        case .m4a:
            if let a = firstAudio { args += ["-map", "0:\(a.index)"] }
            args += ["-vn", "-sn"] + aacArguments(q, channels: channels, stereo: ["256k", "192k", "128k"])
            args += ["-movflags", "+faststart"]

        case .wav:
            if let a = firstAudio { args += ["-map", "0:\(a.index)"] }
            args += ["-vn", "-sn", "-c:a", "pcm_s16le"]
        }

        args.append(output)
        return args
    }

    /// AAC 音频参数：环绕声给更高的码率；超过 5.1 的缩混成 5.1，兼容性更好
    private static func aacArguments(_ q: ConvertQuality,
                                     channels: Int,
                                     stereo: [String] = ["192k", "160k", "128k"]) -> [String] {
        let rate = channels > 2 ? pick(q, "448k", "384k", "256k") : pick(q, stereo[0], stereo[1], stereo[2])
        var args = ["-c:a", "aac", "-b:a", rate]
        if channels > 6 { args += ["-ac", "6"] }
        return args
    }

    /// 写进日志、并在任务完成后显示的提示
    static func notes(options o: ConvertOptions, info: MediaInfo?) -> [String] {
        guard let info = info else { return [] }
        var notes: [String] = []
        let f = o.format
        let toMP4 = f == .mp4H264 || f == .mp4HEVC || f == .remuxMP4
        let bitmap = info.bitmapSubtitles.count
        if toMP4 && bitmap > 0 {
            notes.append("跳过了 \(bitmap) 条图形字幕（MP4 放不下，想保留请用「MKV · 只换封装」）")
        }
        if f == .remuxMP4 {
            let converted = info.audio.filter { !mp4FriendlyAudioCodecs.contains($0.codec) }
            if !converted.isEmpty {
                let names = Set(converted.map { $0.codec.uppercased() }).sorted().joined(separator: "、")
                notes.append("\(names) 音轨已转为 AAC（MP4 / 苹果设备不支持）")
            }
        }
        let singleAudio = f == .movProRes || f == .webm || f.isAudio
        if singleAudio && info.audio.count > 1 {
            notes.append("源文件有 \(info.audio.count) 条音轨，只保留了默认音轨")
        }
        if f == .mp4H264 || f == .mp4HEVC {
            let converted = info.audio.filter { $0.codec != "aac" }
            if info.audio.count > 1 && !converted.isEmpty {
                notes.append("\(info.audio.count) 条音轨都已保留（转为 AAC）")
            }
        }
        if f == .mp4H264 && info.isHDR {
            notes.append("源视频是 HDR，H.264 只有 8 位，暗部渐变可能有色带；想完整保留 HDR 请用 H.265")
        }
        return notes
    }

    // MARK: - ffprobe

    static func probeArguments(_ input: String) -> [String] {
        ["-v", "error",
         "-show_entries",
         "format=duration,size:stream=index,codec_type,codec_name,channels,pix_fmt,color_transfer:stream_disposition=attached_pic,default",
         "-of", "json",
         input]
    }

    /// ffprobe 一般和 ffmpeg 装在同一个文件夹
    static func ffprobePath(nextTo ffmpeg: String) -> String? {
        let fm = FileManager.default
        let sibling = ((ffmpeg as NSString).deletingLastPathComponent as NSString).appendingPathComponent("ffprobe")
        if fm.isExecutableFile(atPath: sibling) { return sibling }
        let resolved = URL(fileURLWithPath: ffmpeg).resolvingSymlinksInPath()
            .deletingLastPathComponent().appendingPathComponent("ffprobe").path
        if fm.isExecutableFile(atPath: resolved) { return resolved }
        return ToolLocator.find("ffprobe")
    }

    /// 读取源文件信息（同步执行，请在后台线程调用）
    static func probe(_ input: String, ffmpegPath: String) -> MediaInfo? {
        guard let ffprobe = ffprobePath(nextTo: ffmpegPath) else { return nil }
        let r = Shell.run(ffprobe, probeArguments(input), timeout: 60)
        guard r.status == 0 else { return nil }
        return parseProbe(r.output)
    }

    private struct ProbeJSON: Decodable {
        struct StreamJSON: Decodable {
            let index: Int
            let codec_type: String?
            let codec_name: String?
            let channels: Int?
            let pix_fmt: String?
            let color_transfer: String?
            let disposition: [String: Int]?
        }
        struct FormatJSON: Decodable {
            let duration: String?
            let size: String?
        }
        let streams: [StreamJSON]?
        let format: FormatJSON?
    }

    /// 解析 ffprobe 的 JSON 输出（前后可能混有警告文字）
    static func parseProbe(_ output: String) -> MediaInfo? {
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}") else { return nil }
        guard let parsed = try? JSONDecoder().decode(ProbeJSON.self, from: Data(output[start...end].utf8)) else { return nil }
        var info = MediaInfo()
        info.streams = (parsed.streams ?? []).map { s in
            MediaInfo.Stream(index: s.index,
                             type: s.codec_type ?? "",
                             codec: s.codec_name ?? "",
                             channels: s.channels ?? 0,
                             pixFmt: s.pix_fmt ?? "",
                             colorTransfer: s.color_transfer ?? "",
                             isAttachedPic: (s.disposition?["attached_pic"] ?? 0) != 0,
                             isDefault: (s.disposition?["default"] ?? 0) != 0)
        }
        info.duration = parsed.format?.duration.flatMap { Double($0) }
        info.size = parsed.format?.size.flatMap { Int64($0) }
        return info
    }

    // MARK: - 磁盘空间

    /// 保存位置的可用空间（字节）
    static func availableSpace(atPath dir: String) -> Int64? {
        #if os(macOS)
        // 包含系统可以随时清理的空间，和 Finder 显示的一致
        if let v = try? URL(fileURLWithPath: dir)
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage {
            return v
        }
        #endif
        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: dir),
           let free = attrs[.systemFreeSize] as? NSNumber {
            return free.int64Value
        }
        return nil
    }

    static func fileSize(_ path: String) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value
    }

    /// 70_100_000_000 → "70.1 GB"
    static func formatBytes(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1_000_000_000
        return gb >= 1 ? String(format: "%.1f GB", gb) : String(format: "%.0f MB", Double(bytes) / 1_000_000)
    }

    private static func pick(_ q: ConvertQuality, _ high: String, _ balanced: String, _ small: String) -> String {
        switch q {
        case .high: return high
        case .balanced: return balanced
        case .small: return small
        }
    }

    /// 缩放滤镜。只缩小、不放大；限制的是短边，和下载时「最高分辨率」的含义一致，竖屏视频也适用。
    /// 宽高都保证是偶数，否则 H.264 / H.265 会报错。
    static func scaleFilter(maxShortSide limit: Int?) -> String {
        guard let limit = limit else {
            return "scale=trunc(iw/2)*2:trunc(ih/2)*2"
        }
        return "scale=w='if(gte(iw,ih),-2,trunc(min(iw,\(limit))/2)*2)'"
            + ":h='if(gte(iw,ih),trunc(min(ih,\(limit))/2)*2,-2)'"
    }

    // MARK: - 文件

    /// 输出文件路径：原文件名 + 新扩展名；已存在时依次尝试「名字 (1)」「名字 (2)」…，绝不覆盖任何文件
    static func outputPath(for input: String, in dir: String, format: ConvertFormat) -> String {
        let base = ((input as NSString).lastPathComponent as NSString).deletingPathExtension
        let ext = format.fileExtension
        let fm = FileManager.default
        var candidate = (dir as NSString).appendingPathComponent("\(base).\(ext)")
        var n = 1
        while fm.fileExists(atPath: candidate) || candidate == input {
            candidate = (dir as NSString).appendingPathComponent("\(base) (\(n)).\(ext)")
            n += 1
        }
        return candidate
    }

    /// 选择文件夹时，只添加里面的这些音视频文件
    static let mediaExtensions: Set<String> = [
        "mp4", "m4v", "mov", "mkv", "webm", "avi", "flv", "wmv", "mpg", "mpeg",
        "ts", "m2ts", "mts", "3gp", "ogv",
        "mp3", "m4a", "aac", "wav", "flac", "ogg", "opus", "wma", "aif", "aiff",
    ]

    /// 把选择/拖入的路径整理成文件列表：文件直接保留，文件夹展开为里面的音视频文件（包括子文件夹）
    static func expandMediaFiles(_ paths: [String]) -> [String] {
        let fm = FileManager.default
        var result: [String] = []
        for path in paths {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue {
                result.append(path)
                continue
            }
            guard let e = fm.enumerator(
                at: URL(fileURLWithPath: path),
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            var found: [String] = []
            for case let url as URL in e where mediaExtensions.contains(url.pathExtension.lowercased()) {
                found.append(url.path)
            }
            result += found.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        return result
    }

    // MARK: - 解析 ffmpeg 输出

    /// 从 "Duration: 00:03:21.47, start: 0.000000, bitrate: 1234 kb/s" 中取出秒数
    static func parseDuration(_ line: String) -> Double? {
        guard let r = line.range(of: "Duration:") else { return nil }
        let value = line[r.upperBound...]
            .split(separator: ",", maxSplits: 1)
            .first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return parseClock(value)
    }

    /// "01:02:03.45" → 3723.45
    static func parseClock(_ s: String) -> Double? {
        let parts = s.split(separator: ":")
        guard parts.count == 3,
              let h = Double(parts[0]), let m = Double(parts[1]), let sec = Double(parts[2]) else { return nil }
        return h * 3600 + m * 60 + sec
    }

    /// 125 → "02:05"，3725 → "1:02:05"
    static func formatClock(_ seconds: Double) -> String {
        let total = Int(max(seconds, 0).rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    /// ffmpeg -progress 输出的 key=value 行，例如 "out_time_us=1234567"、"speed=2.5x"
    static func progressField(_ line: String) -> (key: String, value: String)? {
        guard let eq = line.firstIndex(of: "=") else { return nil }
        let key = line[..<eq]
        guard !key.isEmpty,
              key.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "_") }) else { return nil }
        let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        return (String(key), value)
    }
}
