import Foundation

/// 把界面上的选项翻译成 yt-dlp 命令行参数
enum ArgumentBuilder {
    /// 进度行前缀：YTG|百分比|速度|剩余时间|标题
    static let progressPrefix = "YTG|"
    /// 文件保存完成后输出的前缀：YTGFILE:/完整/路径
    static let filePrefix = "YTGFILE:"

    static func arguments(url: String, options o: DownloadOptions, ffmpegPath: String?) -> [String] {
        var args: [String] = [
            "--newline",
            "--no-colors",
            "--no-mtime",
            "--progress-template",
            "download:\(progressPrefix)%(progress._percent_str)s|%(progress._speed_str)s|%(progress._eta_str)s|%(info.title)s",
            // 每个文件最终保存好之后，打印出它的完整路径（用于“在 Finder 中显示”）
            "--exec", "printf '\(filePrefix)%%s\\n' %(filepath,_filename|)q",
            "-P", o.outputDir,
        ]

        // 文件名：标题（限制长度，避免超过 macOS 文件名上限）
        if o.playlistEnabled {
            args += ["-o", "%(playlist_index&{} - |)s%(title).180B.%(ext)s"]
        } else {
            args += ["-o", "%(title).180B.%(ext)s"]
        }

        if let ffmpeg = ffmpegPath {
            args += ["--ffmpeg-location", ffmpeg]
        }

        // 播放列表
        if o.playlistEnabled {
            args.append("--yes-playlist")
            let items = o.playlistItems.trimmingCharacters(in: .whitespaces)
            if !items.isEmpty { args += ["-I", items] }
        } else {
            args.append("--no-playlist")
        }

        // 画质 / 格式
        let resSort: [String] = (o.resolution == .unlimited || o.preset.isAudio)
            ? [] : ["-S", "res:\(o.resolution.rawValue)"]

        switch o.preset {
        case .editMP4:
            args += ["-f", "bv*[vcodec^=avc]+ba[ext=m4a]/b[ext=mp4]/bv*+ba/b"]
            args += resSort
            args += ["--merge-output-format", "mp4"]
        case .best:
            args += ["-f", "bv*+ba/b"]
            args += resSort
        case .bestMP4:
            args += ["-f", "bv*+ba/b"]
            args += resSort
            // 先合并成 MKV，保证之后一定会转码成 H.264 MP4
            args += ["--merge-output-format", "mkv", "--recode-video", "mp4"]
            args += ["--postprocessor-args",
                     "VideoConvertor:-c:v libx264 -crf 18 -preset medium -pix_fmt yuv420p -c:a aac -b:a 192k"]
        case .audioMP3:
            args += ["-f", "ba/b", "-x", "--audio-format", "mp3", "--audio-quality", "0"]
        case .audioM4A:
            args += ["-f", "ba[ext=m4a]/ba/b", "-x", "--audio-format", "m4a"]
        }

        // 字幕（仅视频）
        if o.subtitlesEnabled && !o.preset.isAudio {
            var langs = o.subtitleLangs.replacingOccurrences(of: " ", with: "")
            if langs.isEmpty { langs = "zh.*,en.*" }
            args += ["--write-subs", "--sub-langs", langs]
            if o.autoSubtitles { args.append("--write-auto-subs") }
            if o.embedSubtitles {
                args.append("--embed-subs")
            } else {
                args += ["--convert-subs", "srt"]
            }
        }

        args += ["--", url]
        return args
    }

    /// 用于在日志里显示一条可复制到终端的命令
    static func shellQuote(_ s: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./:=,+@%")
        if !s.isEmpty && s.unicodeScalars.allSatisfy({ safe.contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    /// 从粘贴的文本里提取所有 http(s) 链接
    static func extractURLs(from text: String) -> [String] {
        let trimSet = CharacterSet(charactersIn: "\"'<>()（）【】[]「」，。,")
        return text
            .components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: trimSet) }
            .filter {
                let l = $0.lowercased()
                return l.hasPrefix("http://") || l.hasPrefix("https://")
            }
    }
}
