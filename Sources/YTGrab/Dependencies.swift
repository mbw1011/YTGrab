import Foundation
import AppKit

/// 在常见位置查找命令行工具。
/// 从 Finder 打开的 App 拿不到终端里的 PATH，所以要自己找。
enum ToolLocator {
    static var home: String { NSHomeDirectory() }

    static var candidateDirs: [String] {
        var dirs = [
            home + "/.homebrew/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            home + "/.local/bin",
            home + "/.deno/bin",
            home + "/bin",
            "/opt/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ]
        let pyBase = home + "/Library/Python"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: pyBase) {
            for v in versions.sorted(by: >) {
                dirs.append("\(pyBase)/\(v)/bin")
            }
        }
        return dirs
    }

    /// 给子进程使用的 PATH（让 yt-dlp 能找到 ffmpeg、deno）
    static var searchPATH: String {
        var parts = candidateDirs
        if let p = ProcessInfo.processInfo.environment["PATH"] {
            for x in p.split(separator: ":").map(String.init) where !parts.contains(x) {
                parts.append(x)
            }
        }
        return parts.joined(separator: ":")
    }

    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPATH
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        return env
    }

    static func find(_ name: String) -> String? {
        let fm = FileManager.default
        for dir in candidateDirs {
            let path = dir + "/" + name
            if fm.isExecutableFile(atPath: path) { return path }
        }
        // 兜底：用登录 shell 查找（会读取 ~/.zprofile 里的 PATH 设置）
        let r = Shell.run("/bin/zsh", ["-lc", "command -v \(name)"], timeout: 8)
        if r.status == 0,
           let last = r.output.split(separator: "\n").last.map({ String($0).trimmingCharacters(in: .whitespaces) }),
           last.hasPrefix("/"),
           fm.isExecutableFile(atPath: last) {
            return last
        }
        return nil
    }
}

/// 管理 yt-dlp / ffmpeg / deno 的检测、安装与更新
final class DependencyManager: ObservableObject {
    @Published var ytdlpPath: String?
    @Published var ffmpegPath: String?
    @Published var denoPath: String?
    @Published var brewPath: String?
    @Published var ytdlpVersion: String?
    @Published var checked = false
    @Published var isChecking = false

    @Published var isWorking = false
    @Published var workTitle = ""
    @Published var log = ""
    @Published var showLog = false

    private var runner: ProcessRunner?

    static let brewInstallCommand =
        "/bin/bash -c \"$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)\""

    init() {
        refresh()
    }

    /// 必需：没有就无法下载
    var missingRequired: [String] {
        var m: [String] = []
        if ytdlpPath == nil { m.append("yt-dlp") }
        if ffmpegPath == nil { m.append("ffmpeg") }
        return m
    }

    /// 推荐：没有 deno 时 YouTube 可能缺格式或失败
    var missingRecommended: [String] {
        denoPath == nil ? ["deno"] : []
    }

    var isReady: Bool { missingRequired.isEmpty }

    func refresh() {
        isChecking = true
        DispatchQueue.global(qos: .userInitiated).async {
            let y = ToolLocator.find("yt-dlp")
            let f = ToolLocator.find("ffmpeg")
            let d = ToolLocator.find("deno")
            let b = ToolLocator.find("brew")
            var version: String? = nil
            if let y = y {
                let r = Shell.run(y, ["--version"], timeout: 30)
                if r.status == 0 {
                    version = r.output
                        .split(separator: "\n")
                        .last
                        .map { String($0).trimmingCharacters(in: .whitespaces) }
                }
            }
            let finalVersion = version
            DispatchQueue.main.async {
                self.ytdlpPath = y
                self.ffmpegPath = f
                self.denoPath = d
                self.brewPath = b
                self.ytdlpVersion = finalVersion
                self.isChecking = false
                self.checked = true
            }
        }
    }

    /// 用 Homebrew 安装缺少的组件
    func installMissing() {
        guard let brew = brewPath else { return }
        let pkgs = missingRequired + missingRecommended
        guard !pkgs.isEmpty else { return }
        run(title: "正在安装 \(pkgs.joined(separator: "、"))（可能需要几分钟）…", executable: brew, arguments: ["install"] + pkgs)
    }

    /// 更新 yt-dlp：Homebrew 安装的用 brew upgrade，否则用 yt-dlp -U
    func updateYtdlp() {
        guard let y = ytdlpPath else { return }
        let resolved = URL(fileURLWithPath: y).resolvingSymlinksInPath().path
        if let brew = brewPath, resolved.contains("/Cellar/") {
            run(title: "正在更新 yt-dlp…", executable: brew, arguments: ["upgrade", "yt-dlp"])
        } else {
            run(title: "正在更新 yt-dlp…", executable: y, arguments: ["-U"])
        }
    }

    private func run(title: String, executable: String, arguments: [String]) {
        guard !isWorking else { return }
        isWorking = true
        workTitle = title
        log = "$ " + ([executable] + arguments).map(ArgumentBuilder.shellQuote).joined(separator: " ") + "\n"
        showLog = true
        let r = ProcessRunner(
            executable: executable,
            arguments: arguments,
            environment: ToolLocator.environment,
            onLine: { [weak self] line in
                self?.appendLog(line)
            },
            onExit: { [weak self] code in
                guard let self = self else { return }
                self.isWorking = false
                self.workTitle = code == 0 ? "完成" : "出错了"
                self.appendLog(code == 0 ? "\n✅ 完成" : "\n❌ 失败（退出码 \(code)）")
                self.runner = nil
                self.refresh()
            }
        )
        runner = r
        do {
            try r.start()
        } catch {
            isWorking = false
            workTitle = "出错了"
            appendLog("无法启动：\(error.localizedDescription)")
            runner = nil
        }
    }

    private func appendLog(_ line: String) {
        log += line + "\n"
        if log.count > 200_000 {
            log = String(log.suffix(150_000))
        }
    }
}
