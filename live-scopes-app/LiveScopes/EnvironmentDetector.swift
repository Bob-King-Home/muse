import Foundation

/// 环境检测：当前是不是跑在 LiveContainer 里。
/// LiveContainer 里装的 App 用不了任何 App 扩展（官方 FAQ 原话：扩展注册不上，
/// 因为 LiveContainer 是沙盒、SpringBoard 不知道容器里装了什么 App），
/// 所以广播扩展（录屏抓屏 + 画中画浮窗）在容器里永远走不通——
/// 悬浮页的大录屏按钮在那里点了也没反应，不是按钮坏了，是这条路根本不存在。
/// 判断方法：客串 App 是从 LiveContainer 容器目录里加载的，
/// bundle 路径或 home 目录里带 "LiveContainer"。
enum EnvironmentDetector {
    /// 是否跑在 LiveContainer 里
    static var isRunningInLiveContainer: Bool {
        Bundle.main.bundlePath.localizedCaseInsensitiveContains("LiveContainer")
            || NSHomeDirectory().localizedCaseInsensitiveContains("LiveContainer")
    }
}
