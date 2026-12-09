import SwiftUI

@main
struct LiveScopesApp: App {
    init() {
        // 调试图：启动参数 -TestPasteboardFrame 时往剪贴板写一张测试示波器图，
        // 模拟器里没有真广播扩展，也能验证主 App 这一侧的剪贴板读帧路径。
        if ProcessInfo.processInfo.arguments.contains("-TestPasteboardFrame") {
            BroadcastPasteboard.writeTestFrame()
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
