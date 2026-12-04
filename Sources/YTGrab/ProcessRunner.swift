import Foundation

/// 运行一个外部命令，逐行把输出（stdout + stderr）回调到主线程
final class ProcessRunner {
    private let process = Process()
    private let pipe = Pipe()
    private let ioQueue = DispatchQueue(label: "YTGrab.ProcessRunner.io")
    private var buffer = Data()
    private var didEOF = false
    private var didExit = false
    private var didFinish = false
    private var exitCode: Int32 = 0
    private let onLine: (String) -> Void
    private let onExit: (Int32) -> Void

    init(executable: String,
         arguments: [String],
         environment: [String: String],
         onLine: @escaping (String) -> Void,
         onExit: @escaping (Int32) -> Void) {
        self.onLine = onLine
        self.onExit = onExit
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
    }

    var isRunning: Bool { process.isRunning }

    func start() throws {
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            self.ioQueue.async { self.consume(data) }
        }
        process.terminationHandler = { proc in
            let code = proc.terminationStatus
            self.ioQueue.async {
                self.didExit = true
                self.exitCode = code
                self.finishIfPossible()
            }
            // 万一子进程还占着管道，1.5 秒后无论如何都结束
            self.ioQueue.asyncAfter(deadline: .now() + 1.5) {
                self.didEOF = true
                self.flushBuffer()
                self.finishIfPossible()
            }
        }
        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            throw error
        }
    }

    /// 温和地停止（相当于按 Ctrl+C），几秒后仍未退出则强制结束
    func cancel() {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        Self.signalChildren(of: pid, signal: "-INT")
        process.interrupt()
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
            guard self.process.isRunning else { return }
            Self.signalChildren(of: pid, signal: "-TERM")
            self.process.terminate()
        }
    }

    func terminate() {
        guard process.isRunning else { return }
        Self.signalChildren(of: process.processIdentifier, signal: "-TERM")
        process.terminate()
    }

    private static func signalChildren(of pid: Int32, signal: String) {
        _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/pkill"), arguments: [signal, "-P", "\(pid)"])
    }

    // MARK: - 以下都在 ioQueue 上执行

    private func consume(_ data: Data) {
        if didEOF { return }
        if data.isEmpty {
            didEOF = true
            flushBuffer()
            finishIfPossible()
            return
        }
        buffer.append(data)
        while let idx = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let lineData = buffer.subdata(in: buffer.startIndex..<idx)
            buffer.removeSubrange(buffer.startIndex...idx)
            if !lineData.isEmpty { emit(lineData) }
        }
    }

    private func flushBuffer() {
        if !buffer.isEmpty {
            emit(buffer)
            buffer.removeAll()
        }
    }

    private func emit(_ data: Data) {
        let line = String(decoding: data, as: UTF8.self)
        let handler = onLine
        DispatchQueue.main.async { handler(line) }
    }

    private func finishIfPossible() {
        guard didExit, didEOF, !didFinish else { return }
        didFinish = true
        pipe.fileHandleForReading.readabilityHandler = nil
        let code = exitCode
        let handler = onExit
        DispatchQueue.main.async { handler(code) }
    }
}

/// 同步执行一个短命令（用于检测版本、查找路径）
enum Shell {
    struct Result {
        var status: Int32
        var output: String
    }

    private final class Box {
        var data = Data()
    }

    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 20) -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.environment = ToolLocator.environment
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        do {
            try p.run()
        } catch {
            return Result(status: -1, output: error.localizedDescription)
        }
        let box = Box()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            box.data = pipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline {
            usleep(50_000)
        }
        if p.isRunning { p.terminate() }
        p.waitUntilExit()
        _ = group.wait(timeout: .now() + 2)
        return Result(status: p.terminationStatus, output: String(decoding: box.data, as: UTF8.self))
    }
}
