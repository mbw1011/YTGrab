import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct YTGrabApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var deps: DependencyManager
    @StateObject private var manager: DownloadManager

    init() {
        let d = DependencyManager()
        _deps = StateObject(wrappedValue: d)
        _manager = StateObject(wrappedValue: DownloadManager(deps: d))
    }

    var body: some Scene {
        Window("YTGrab 视频下载", id: "main") {
            ContentView()
                .environmentObject(deps)
                .environmentObject(manager)
                .frame(minWidth: 720, minHeight: 660)
        }
        .windowResizability(.contentMinSize)
    }
}
