import AVFoundation
import AVKit
import Combine
import CoreGraphics
import UIKit

// MARK: - 示波器 overlay 渲染（画进画中画小窗的画面里）

/// 把一帧 ScopeData 画成一张小图（波形 + 矢量），交给视频合成层当 contents。
/// 画法和屏上的 WaveformView / VectorscopeView 同一套（同色、同刻度、同密度阈值），
/// 只是画在 CG 图里，不走 SwiftUI Canvas。
/// 渲染尺寸是底条的实际像素（宽最多 720），约 6fps 刷新，CPU 毫无压力。
enum ScopeOverlayRenderer {
    /// 底条在画面里的高度占比（画面高度的 22%）
    static let stripHeightRatio: CGFloat = 0.22
    /// 波形绿：和 MonitorTheme.accent 同一个绿
    private static let waveGreen = UIColor(red: 0.16, green: 0.60, blue: 0.36, alpha: 1.0)

    static func render(data: ScopeData, size: CGSize) -> CGImage? {
        let w = size.width
        let h = size.height
        guard w > 0, h > 0 else { return nil }
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: w, height: h))
        let image = renderer.image { context in
            let cg = context.cgContext
            // 底：半透明近黑 + 顶上一条细线
            cg.setFillColor(UIColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 0.62).cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: w, height: h))
            cg.setStrokeColor(UIColor(white: 1, alpha: 0.14).cgColor)
            cg.setLineWidth(1)
            cg.move(to: CGPoint(x: 0, y: 0.5))
            cg.addLine(to: CGPoint(x: w, y: 0.5))
            cg.strokePath()

            let labelFont = UIFont.systemFont(ofSize: 10)
            let labelColor = UIColor(white: 1, alpha: 0.6)
            let waveTop: CGFloat = 6
            let waveBottom = h - 18
            let waveH = waveBottom - waveTop

            // --- 波形（左 60%）：亮度波形 + IRE 刻度 ---
            let waveX: CGFloat = 8
            let waveW = w * 0.60 - 16
            for ire in [0, 25, 50, 75, 100] {
                let y = waveBottom - CGFloat(ire) / 100 * waveH
                cg.setStrokeColor(UIColor(white: 1, alpha: ire == 0 || ire == 100 ? 0.45 : 0.18).cgColor)
                cg.setLineWidth(0.5)
                cg.move(to: CGPoint(x: waveX, y: y))
                cg.addLine(to: CGPoint(x: waveX + waveW, y: y))
                cg.strokePath()
            }
            let colW = waveW / CGFloat(ScopeEngine.waveformColumns)
            let rowH = waveH / CGFloat(ScopeEngine.waveformRows)
            for (col, column) in data.waveformLuma.enumerated() {
                for (row, density) in column.enumerated() where density > 0.02 {
                    let x = waveX + CGFloat(col) * colW
                    let y = waveBottom - CGFloat(row + 1) * rowH
                    cg.setFillColor(waveGreen.withAlphaComponent(0.2 + 0.8 * CGFloat(density)).cgColor)
                    cg.fill(CGRect(x: x, y: y, width: max(1, colW), height: rowH + 0.5))
                }
            }
            ("波形" as NSString).draw(
                at: CGPoint(x: waveX, y: h - 15),
                withAttributes: [.font: labelFont, .foregroundColor: labelColor]
            )

            // --- 矢量（右）：外圈 + 十字 + 肤色线 + 采样点 ---
            let vectorSide = min(waveH, w * 0.34)
            let vectorLeft = w - 8 - vectorSide
            let vectorTop = waveTop
            let center = CGPoint(x: vectorLeft + vectorSide / 2, y: vectorTop + vectorSide / 2)
            let radius = vectorSide / 2 - 3
            cg.setStrokeColor(UIColor(white: 1, alpha: 0.5).cgColor)
            cg.setLineWidth(0.75)
            cg.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            cg.setStrokeColor(UIColor(white: 1, alpha: 0.25).cgColor)
            cg.setLineWidth(0.5)
            cg.move(to: CGPoint(x: center.x - radius, y: center.y))
            cg.addLine(to: CGPoint(x: center.x + radius, y: center.y))
            cg.move(to: CGPoint(x: center.x, y: center.y - radius))
            cg.addLine(to: CGPoint(x: center.x, y: center.y + radius))
            cg.strokePath()
            // 肤色线：123°（和屏上矢量图同一个方向）
            let angle = 123.0 * Double.pi / 180
            let skinEnd = CGPoint(
                x: center.x + radius * CGFloat(cos(angle)),
                y: center.y - radius * CGFloat(sin(angle))
            )
            cg.setStrokeColor(UIColor.orange.withAlphaComponent(0.8).cgColor)
            cg.setLineWidth(1)
            cg.move(to: center)
            cg.addLine(to: skinEnd)
            cg.strokePath()
            let cellW = vectorSide / CGFloat(ScopeEngine.vectorSize)
            let cellH = vectorSide / CGFloat(ScopeEngine.vectorSize)
            for gx in 0..<ScopeEngine.vectorSize {
                for gy in 0..<ScopeEngine.vectorSize {
                    let density = data.vectorscope[gx][gy]
                    guard density > 0.02 else { continue }
                    let rect = CGRect(
                        x: vectorLeft + CGFloat(gx) * cellW,
                        y: vectorTop + CGFloat(ScopeEngine.vectorSize - 1 - gy) * cellH,
                        width: max(1, cellW), height: max(1, cellH)
                    )
                    cg.setFillColor(UIColor.cyan.withAlphaComponent(0.25 + 0.75 * CGFloat(density)).cgColor)
                    cg.fill(rect)
                }
            }
            let vectorLabel = "矢量" as NSString
            let labelSize = vectorLabel.size(withAttributes: [.font: labelFont])
            vectorLabel.draw(
                at: CGPoint(x: w - 8 - labelSize.width, y: h - 15),
                withAttributes: [.font: labelFont, .foregroundColor: labelColor]
            )
        }
        return image.cgImage
    }
}

// MARK: - 画中画浮窗

/// 画中画浮窗：把示波器合进视频画面，再用系统画中画浮在任何 App 上面。
/// 不需要广播扩展、不需要录屏——播的是播放器自己的流，所以 LiveContainer 里也能用。
/// 做法：AVVideoCompositionCoreAnimationTool（视频层 + 底条示波器层）
///      + AVPictureInPictureController（系统小窗）。
/// 关掉就撤掉合成、回到普通播放器，播放器原有功能一行没动。
final class PiPScopeManager: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    @Published private(set) var isEnabled = false
    @Published private(set) var isActive = false
    @Published private(set) var errorMessage: String?

    var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    private weak var playerLayer: AVPlayerLayer?
    private weak var player: AVPlayer?
    private var pipController: AVPictureInPictureController?
    private var composition: AVMutableVideoComposition?
    private var overlayLayer: CALayer?
    /// 底条图的渲染尺寸（宽最多 720，省 CPU）
    private var overlayRenderSize = CGSize.zero
    private var lastRender = Date.distantPast
    private var rendering = false
    private let workQueue = DispatchQueue(label: "livescopes.pip-overlay", qos: .userInitiated)

    func attach(playerLayer: AVPlayerLayer?) {
        self.playerLayer = playerLayer
    }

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
        guard let layer = playerLayer, layer.player != nil else {
            errorMessage = "播放器还没准备好，稍后再点"
            return
        }
        self.player = player
        // 画中画切后台继续播，需要播放类音频会话（Info.plist 里 audio 后台模式已开）
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        // 合成：视频层 + 底条示波器层；画面尺寸按当前流来，拿不到就按 720×1280
        let rawSize = player.currentItem?.presentationSize ?? CGSize(width: 720, height: 1280)
        let renderSize = (rawSize.width > 0 && rawSize.height > 0) ? rawSize : CGSize(width: 720, height: 1280)
        let (composition, overlay, overlaySize) = Self.buildComposition(renderSize: renderSize)
        self.composition = composition
        self.overlayLayer = overlay
        self.overlayRenderSize = overlaySize
        player.currentItem?.videoComposition = composition
        if player.rate == 0 { player.play() }
        guard let controller = AVPictureInPictureController(playerLayer: layer) else {
            errorMessage = "画中画开不了，先让画面播起来再点"
            removeComposition(from: player)
            return
        }
        controller.delegate = self
        pipController = controller
        isEnabled = true
        controller.startPictureInPicture()
    }

    /// 关小窗、撤合成，回到普通播放器（关两次也没事，幂等）。
    func disable() {
        let wasActive = isActive
        isEnabled = false
        isActive = false
        if wasActive { pipController?.stopPictureInPicture() }
        if let player { removeComposition(from: player) }
        pipController = nil
    }

    private func removeComposition(from player: AVPlayer) {
        player.currentItem?.videoComposition = nil
        composition = nil
        overlayLayer = nil
    }

    /// 新一帧示波器数据来了：节流到约 6fps，画进底条图层（后台画、主线程贴）。
    func updateOverlay(data: ScopeData) {
        guard isEnabled, let overlay = overlayLayer else { return }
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
                // 期间开关关过、或合成重建过，就别往旧图层上贴
                guard self.isEnabled, self.overlayLayer === overlay else { return }
                if let image { overlay.contents = image }
            }
        }
    }

    // MARK: - 合成层树

    /// 视频层（画面）+ 底条示波器层。instructions 为空时播放走默认直通，只叠动画层。
    private static func buildComposition(renderSize: CGSize) -> (AVMutableVideoComposition, CALayer, CGSize) {
        let composition = AVMutableVideoComposition()
        composition.renderSize = renderSize
        composition.frameDuration = CMTime(value: 1, timescale: 30)
        let parentLayer = CALayer()
        parentLayer.frame = CGRect(origin: .zero, size: renderSize)
        let videoLayer = CALayer()
        videoLayer.frame = parentLayer.bounds
        parentLayer.addSublayer(videoLayer)
        // 底条：示波器画在这里，贴着画面底部。
        // 注意：视频合成的图层树以左下角为原点（y=0 是画面底部），和 UIKit 相反；
        // 真机上如果底条跑到画面顶部去了，把这里改成 y = renderSize.height - stripHeight 即可。
        let stripHeight = renderSize.height * ScopeOverlayRenderer.stripHeightRatio
        let overlayLayer = CALayer()
        overlayLayer.frame = CGRect(x: 0, y: 0, width: renderSize.width, height: stripHeight)
        overlayLayer.contentsGravity = .resize
        parentLayer.addSublayer(overlayLayer)
        composition.animationTool = AVVideoCompositionCoreAnimationTool(
            postProcessingAsVideoLayer: videoLayer, in: parentLayer)
        // 渲染尺寸：宽最多 720（示波器是色块，半分辨率够看，又省 CPU）
        let renderWidth = min(720, renderSize.width)
        let overlaySize = CGSize(width: renderWidth, height: renderWidth * stripHeight / renderSize.width)
        return (composition, overlayLayer, overlaySize)
    }

    // MARK: - AVPictureInPictureControllerDelegate（主线程回调）

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        isActive = true
        errorMessage = nil
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        // 用户直接关了小窗（或点了小窗的还原）：和自己关掉一样处理，恢复普通播放器
        isEnabled = false
        isActive = false
        if let player { removeComposition(from: player) }
        pipController = nil
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        errorMessage = "画中画没打开，再点一次试试"
        isEnabled = false
        isActive = false
        if let player { removeComposition(from: player) }
        pipController = nil
    }
}
