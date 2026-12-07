import SwiftUI
import AppKit

struct QueueView: View {
    @EnvironmentObject var manager: DownloadManager

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("任务队列").font(.headline)
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("清除已完成") { manager.clearFinished() }
                    .disabled(!manager.tasks.contains { $0.isDone })
            }
            .padding(.horizontal)
            .padding(.vertical, 8)

            if manager.tasks.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray")
                        .font(.system(size: 36))
                        .foregroundStyle(.tertiary)
                    Text("还没有任务。粘贴链接后点「下载」，或者在「转换格式」里添加文件。")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(manager.tasks) { task in
                        TaskRow(task: task)
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private var summary: String {
        let total = manager.tasks.count
        if total == 0 { return "" }
        let done = manager.tasks.filter { $0.status == .finished }.count
        let pending = manager.tasks.filter { $0.status == .waiting || $0.isActive }.count
        return "共 \(total) 个 · 完成 \(done) · 进行中/等待 \(pending)"
    }
}

struct TaskRow: View {
    @ObservedObject var task: DownloadTask
    @EnvironmentObject var manager: DownloadManager

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            statusIcon
                .font(.title2)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 4) {
                Text(task.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(task.source)

                progressBar

                Text(task.statusText)
                    .font(.caption)
                    .foregroundStyle(statusColor)
                    .lineLimit(2)
                    .textSelection(.enabled)

                Text(task.summary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                switch task.status {
                case .waiting, .downloading, .converting, .processing:
                    iconButton("xmark.circle", help: "取消") { manager.cancel(task) }
                case .failed, .cancelled:
                    iconButton("arrow.clockwise", help: task.isConversion ? "重新转换" : "重试（会接着之前的进度继续）") {
                        manager.retry(task)
                    }
                case .finished:
                    iconButton("magnifyingglass", help: "在 Finder 中显示") { manager.reveal(task) }
                    if !task.filePaths.isEmpty {
                        iconButton("arrow.triangle.2.circlepath", help: "转换格式") { manager.sendToConverter(task) }
                    }
                }
                iconButton("doc.text", help: "查看日志") { task.showLog = true }
                if !task.isActive {
                    iconButton("trash", help: "从列表中移除（不会删除文件）") { manager.remove(task) }
                }
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button(task.isConversion ? "复制源文件路径" : "复制链接") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(task.source, forType: .string)
            }
            Button("查看日志") { task.showLog = true }
            if task.status == .finished {
                Button("在 Finder 中显示") { manager.reveal(task) }
                if !task.filePaths.isEmpty {
                    Button("转换格式…") { manager.sendToConverter(task) }
                }
            }
        }
        .sheet(isPresented: $task.showLog) {
            TaskLogSheet(task: task)
        }
    }

    @ViewBuilder
    private var progressBar: some View {
        switch task.status {
        case .downloading:
            ProgressView(value: task.progress)
                .progressViewStyle(.linear)
        case .converting:
            if task.duration != nil {
                ProgressView(value: task.progress)
                    .progressViewStyle(.linear)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }
        case .processing:
            ProgressView()
                .progressViewStyle(.linear)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch task.status {
        case .waiting:
            Image(systemName: "clock").foregroundStyle(.secondary)
        case .downloading:
            Image(systemName: "arrow.down.circle").foregroundStyle(Color.accentColor)
        case .converting:
            Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(Color.accentColor)
        case .processing:
            Image(systemName: "gearshape.2").foregroundStyle(Color.orange)
        case .finished:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.red)
        case .cancelled:
            Image(systemName: "xmark.circle").foregroundStyle(.secondary)
        }
    }

    private var statusColor: Color {
        if case .failed = task.status { return .red }
        return .secondary
    }

    private func iconButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15))
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}

struct TaskLogSheet: View {
    @ObservedObject var task: DownloadTask
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(task.title)
                .font(.headline)
                .lineLimit(1)
            Text(task.source)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            LogTextView(text: task.log.joined(separator: "\n"))
            HStack {
                Button("复制日志") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(task.log.joined(separator: "\n"), forType: .string)
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 680, height: 440)
    }
}
