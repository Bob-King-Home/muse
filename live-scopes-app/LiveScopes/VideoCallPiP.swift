import AVFoundation
import AVKit
import Combine
import UIKit

// MARK: - 视频通话画中画浮窗（最小验证）

/// 用 iOS 15+ 公开 API 把播放器 + 示波器叠加层变成系统级浮窗：
/// AVPictureInPictureVideoCallViewController（装内容的容器）
/// + AVPictureInPictureController(contentSource: .init(activeVideoCallSourceView:contentViewController:))。
/// 思路参考 GlobalRefresh-PiP / Delta Chat 的公开写法自己重写，没复制任何一行代码；
/// 没用私有 API，也没用“画中画共存保护”。
/// 和合成路线（PiPScopeManager）的区别：示波器是 UIView 直接叠在播放器上，
/// 不用每帧重生成图层内容、不经过视频再压缩、开关零成本。
/// 这只是最小验证：真机上能弹出来、切到抖音后小窗存活、内容实时更新，才算走通。
final class VideoCallPiPManager: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    @Published private(set) var isEnabled = false
    @Published private(set) var isActive = false
    @Published private(set) var errorMessage: String?

    var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    /// 浮窗尺寸：9:16 竖屏，和直播流同比例
    static let contentSize = CGSize(width: 360, height: 640)

    private weak var player: AVPlayer?
    private var pipController: AVPictureInPictureController?
    private var callViewController: AVPictureInPictureVideoCallViewController?
    private var overlayImageView: UIImageView?
    /// 示波器底条图的渲染尺寸（宽 720，示波器是色块，半分辨率够看）
    private var overlayRenderSize = CGSize(width: 720, height: 720 * 0.22 * 640 / 360)
    private var lastRender = Date.distantPast
    private var rendering = false
    private let workQueue = DispatchQueue(label: "livescopes.videocall-pip-overlay", qos: .userInitiated)

    func setEnabled(_ enabled: Bool, player: AVPlayer) {
        if enabled { enable(player: player) } else { disable() }
    }

    private func enable(player: AVPlayer) {
        guard !isEnabled else { return }
        errorMessage = nil
        guard isSupported else {
            errorMessage = "这台手机不支持画中画"
            return
        }
        guard player.currentItem != nil else {
            errorMessage = "播放器还没准备好，稍后再点"
            return
        }
        guard let window = Self.keyWindow() else {
            errorMessage = "画中画开不了，再点一次试试"
            return
        }
        self.player = player
        // 画中画切后台继续播，需要播放类音频会话（Info.plist 里 audio 后台模式已开）
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        if player.rate == 0 { player.play() }

        // 内容：播放器画面（和主播放器共用同一个 AVPlayer）+ 底部示波器条
        let size = Self.contentSize
        let container = UIView(frame: CGRect(origin: .zero, size: size))
        container.backgroundColor = .black
        container.isUserInteractionEnabled = false
        let playerLayer = AVPlayerLayer(player: player)
        playerLayer.frame = container.bounds
        playerLayer.videoGravity = .resizeAspect
        container.layer.addSublayer(playerLayer)
        let stripHeight = size.height * ScopeOverlayRenderer.stripHeightRatio
        let overlay = UIImageView(frame: CGRect(x: 0, y: size.height - stripHeight, width: size.width, height: stripHeight))
        overlay.contentMode = .scaleToFill
        overlay.backgroundColor = .clear
        container.addSubview(overlay)
        overlayImageView = overlay

        // 容器控制器：preferredContentSize 决定小窗尺寸；它的 view 要挂在窗口里，系统才渲染它。
        // 最小验证先把它放在窗口左上角、看得见的位置（和主播放器是同一个画面，只是重复显示）；
        // 真机验证通过后再考虑藏起来——藏起来之前要先确认小窗不黑屏。
        let vc = AVPictureInPictureVideoCallViewController()
        vc.preferredContentSize = size
        vc.view.frame = CGRect(origin: .zero, size: size)
        vc.view.isUserInteractionEnabled = false
        vc.view.addSubview(container)
        window.addSubview(vc.view)
        callViewController = vc

        let source = AVPictureInPictureController.ContentSource(activeVideoCallSourceView: vc.view, contentViewController: vc)
        guard let controller = AVPictureInPictureController(contentSource: source) else {
            errorMessage = "画中画开不了，先让画面播起来再点"
            cleanup()
            return
        }
        controller.delegate = self
        pipController = controller
        isEnabled = true
        controller.startPictureInPicture()
    }

    /// 关小窗、撤掉容器，回到普通播放器（关两次也没事，幂等）。
    func disable() {
        let wasActive = isActive
        isEnabled = false
        isActive = false
        if wasActive { pipController?.stopPictureInPicture() }
        cleanup()
    }

    private func cleanup() {
        callViewController?.view.removeFromSuperview()
        callViewController = nil
        pipController = nil
        overlayImageView = nil
    }

    /// 新一帧示波器数据来了：节流到约 6fps，画进底条图（后台画、主线程贴）。
    func updateOverlay(data: ScopeData) {
        guard isEnabled, let overlay = overlayImageView else { return }
        let now = Date()
        guard now.timeIntervalSince(lastRender) >= 0.15, !rendering else { return }
        rendering = true
        lastRender = now
        let size = overlayRenderSize
        workQueue.async { [weak self] in
            let image = ScopeOverlayRenderer.render(data: data, size: size)
            DispatchQueue.main.async {
                guard let self else { return }
                self.rendering = false
                // 期间开关关过，就别往旧图上贴
                guard self.isEnabled, self.overlayImageView === overlay else { return }
                if let image { overlay.image = UIImage(cgImage: image) }
            }
        }
    }

    private static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
    }

    // MARK: - AVPictureInPictureControllerDelegate（主线程回调）

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        isActive = true
        errorMessage = nil
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        // 用户直接关了小窗（或点了小窗的还原）：和自己关掉一样处理
        isEnabled = false
        isActive = false
        cleanup()
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        errorMessage = "画中画没打开，再点一次试试"
        isEnabled = false
        isActive = false
        cleanup()
    }
}
