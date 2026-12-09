import Foundation

/// 悬浮示波器实验模式：广播扩展与主 App 之间的共享约定（App Groups）。
/// 扩展和主 App 是两个进程，互相调不到方法，只能通过共享容器 + Darwin 通知同步。
enum BroadcastShared {
    /// 两个 target 共用的 App Group（两个 entitlements 文件里也要写同一个）
    static let appGroupID = "group.com.example.livescopes"
    /// 广播扩展的 Bundle ID（RPSystemBroadcastPickerView 用它直接选中我们的扩展）
    static let broadcastExtensionBundleID = "com.example.livescopes.broadcast"

    // MARK: 共享 UserDefaults 里的键

    /// 扩展是不是正在抓屏
    static let isBroadcastingKey = "floatingScopes.isBroadcasting"
    /// 最新一帧示波器图的序号（每次写新图 +1，主 App 靠它判断有没有新帧）
    static let frameSequenceKey = "floatingScopes.frameSequence"
    /// 最新一帧写进共享容器的时间（Unix 时间戳，主 App 用来算“几秒前收到画面”）
    static let frameUpdatedAtKey = "floatingScopes.frameUpdatedAt"
    /// 画中画里显示哪种示波器（FloatingScopeKind 的 rawValue，主 App 界面里选好再进画中画）
    static let pipScopeKindKey = "floatingScopes.pipScopeKind"
    /// 波形模式：亮度 / RGB 分量（FloatingWaveformMode 的 rawValue）
    static let pipWaveformModeKey = "floatingScopes.pipWaveformMode"

    // MARK: 共享容器里的文件

    /// 扩展算好的示波器组合图（PNG，480×360），主 App 定时读
    static let frameFileName = "floating-scope-frame.png"

    // MARK: Darwin 通知（扩展发，主 App 听）

    /// 抓屏状态变了（开始 / 暂停 / 结束）
    static let broadcastStateDidChange = "com.example.livescopes.broadcastStateDidChange"
    /// 写了新的一帧示波器图
    static let frameDidUpdate = "com.example.livescopes.frameDidUpdate"
    /// 抓屏正常结束了（用户点顶部红条 → 停止）
    static let broadcastFinished = "com.example.livescopes.broadcastFinished"

    static func sharedContainerURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
    }

    static func sharedDefaults() -> UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    static func postNotification(_ name: String) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name as CFString),
            nil, nil, true
        )
    }
}

/// 画中画里显示哪种示波器（主 App 界面里选，扩展按这个画）。
enum FloatingScopeKind: String, CaseIterable {
    case combo       // 波形 + 矢量 + 溢出数字（默认）
    case waveform    // 只有波形
    case vectorscope // 只有矢量
    case histogram   // 只有直方图

    var label: String {
        switch self {
        case .combo: return "组合"
        case .waveform: return "波形图"
        case .vectorscope: return "矢量示波器"
        case .histogram: return "直方图"
        }
    }
}

/// 波形模式：亮度波形 / RGB 分量。
enum FloatingWaveformMode: String, CaseIterable {
    case luma
    case parade

    var label: String {
        switch self {
        case .luma: return "亮度波形"
        case .parade: return "RGB 分量"
        }
    }
}
