import Foundation

/// 监听广播扩展的状态：扩展在另一个进程，调不到方法，
/// 只能靠 App Group UserDefaults + Darwin 通知同步（参考文章第 2 节）。
/// 别用定时器轮询 UserDefaults，又费电又容易错过开始/停止的瞬间。
final class BroadcastStatusObserver: ObservableObject {
    @Published private(set) var isBroadcasting = false

    /// 收到新的一帧示波器图时调（主 App 用来立刻去读，不用等定时器）。
    var onFrameUpdate: (() -> Void)?

    init() {
        addObserver(for: BroadcastShared.broadcastStateDidChange)
        addObserver(for: BroadcastShared.frameDidUpdate)
        refresh()
    }

    deinit {
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            nil, nil
        )
    }

    private func addObserver(for name: String) {
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, cfName, _, _ in
                guard let observer else { return }
                let status = Unmanaged<BroadcastStatusObserver>.fromOpaque(observer).takeUnretainedValue()
                let nameString = cfName.map { $0.rawValue as String } ?? ""
                Task { @MainActor in
                    status.handleNotification(nameString)
                }
            },
            name as CFString,
            nil,
            .deliverImmediately
        )
    }

    private func handleNotification(_ name: String) {
        if name == BroadcastShared.frameDidUpdate {
            onFrameUpdate?()
        }
        refresh()
    }

    func refresh() {
        isBroadcasting = BroadcastShared.sharedDefaults().bool(forKey: BroadcastShared.isBroadcastingKey)
    }
}
