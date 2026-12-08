import SwiftUI

struct ContentView: View {
    var body: some View {
        // 云端模拟器验证用：启动参数 -ShowFloatingPage 直接打开悬浮页截图。
        // 正常启动走首页，不影响使用。
        if ProcessInfo.processInfo.arguments.contains("-ShowFloatingPage") {
            NavigationStack {
                FloatingScopesView()
            }
            .preferredColorScheme(.dark)
        } else {
            HomeView()
                .preferredColorScheme(.dark)
        }
    }
}
