import Foundation

/// 把「转换格式」的选项翻译成 ffmpeg 命令行参数，以及转换用到的小工具
enum ConvertArguments {
    /// GIF 在「不限」分辨率时使用的短边上限
    static let gifDefaultLimit = 480

    static func arguments(input: String, output: String, options o: ConvertOptions) -> [String] {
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

        switch o.format {
        case .mp4H264:
            args += ["-vf", scaleFilter(maxShortSide: limit)]
            args += ["-c:v", "libx264", "-crf", pick(q, "18", "23", "28"), "-preset", "medium", "-pix_fmt", "yuv420p"]
            args += ["-c:a", "aac", "-b:a", pick(q, "192k", "160k", "128k")]
            args += ["-c:s", "mov_text", "-movflags", "+faststart"]

        case .mp4HEVC:
            args += ["-vf", scaleFilter(maxShortSide: limit)]
            // hvc1 标签：QuickTime、Final Cut、iPhone 才能识别
            args += ["-c:v", "libx265", "-crf", pick(q, "22", "26", "30"), "-preset", "medium",
                     "-pix_fmt", "yuv420p", "-tag:v", "hvc1", "-x265-params", "log-level=error"]
            args += ["-c:a", "aac", "-b:a", pick(q, "192k", "160k", "128k")]
            args += ["-c:s", "mov_text", "-movflags", "+faststart"]

        case .movProRes:
            args += ["-vf", scaleFilter(maxShortSide: limit)]
            // profile：3 = 422 HQ，2 = 422，1 = 422 LT
            args += ["-c:v", "prores_ks", "-profile:v", pick(q, "3", "2", "1"),
                     "-pix_fmt", "yuv422p10le", "-vendor", "apl0"]
            args += ["-c:a", "pcm_s16le", "-sn"]

        case .webm:
            args += ["-vf", scaleFilter(maxShortSide: limit)]
            args += ["-c:v", "libvpx-vp9", "-crf", pick(q, "24", "31", "38"), "-b:v", "0",
                     "-row-mt", "1", "-deadline", "good", "-cpu-used", "4"]
            args += ["-c:a", "libopus", "-b:a", pick(q, "160k", "128k", "96k"), "-sn"]

        case .remuxMP4:
            // V（大写）= 不含封面图的视频流
            args += ["-map", "0:V?", "-map", "0:a?", "-map", "0:s?"]
            args += ["-c", "copy", "-c:s", "mov_text", "-movflags", "+faststart"]

        case .remuxMKV:
            args += ["-map", "0:V?", "-map", "0:a?", "-map", "0:s?"]
            args += ["-c", "copy", "-c:s", "srt"]

        case .gif:
            let fps = pick(q, "20", "15", "10")
            let scale = scaleFilter(maxShortSide: limit ?? gifDefaultLimit) + ":flags=lanczos"
            // 先生成调色板再上色，颜色比直接转好很多
            args += ["-vf", "fps=\(fps),\(scale),split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=5"]
            args += ["-loop", "0", "-an", "-sn"]

        case .mp3:
            args += ["-vn", "-sn", "-c:a", "libmp3lame", "-q:a", pick(q, "0", "2", "5"), "-id3v2_version", "3"]

        case .m4a:
            args += ["-vn", "-sn", "-c:a", "aac", "-b:a", pick(q, "256k", "192k", "128k"), "-movflags", "+faststart"]

        case .wav:
            args += ["-vn", "-sn", "-c:a", "pcm_s16le"]
        }

        args.append(output)
        return args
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
