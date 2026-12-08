import AVFoundation
import CoreVideo
import UIKit

/// 取帧器：AVPlayer + AVPlayerItemVideoOutput，每秒约取 10 帧，
/// 把帧缩放到 320 宽左右再交给 ScopeEngine 算示波器，保证手机不卡。
/// 画面本身用 AVPlayerLayer 正常播，示波器只读解码后的帧——
/// 所以看到的是平台压缩后的画面，不是摄像机原始信号，判断曝光色彩够用，
/// 但别拿它当调色监看的绝对标准。
final class FrameGrabber: ObservableObject {
    @Published private(set) var scopeData: ScopeData?
    @Published private(set) var overlayImage: CGImage?
    @Published private(set) var isFrozen = false

    /// 伪彩色 / 斑马纹开关（直接叠在画面上）
    var showFalseColor = false
    var showZebra = false

    private var player: AVPlayer?
    private var videoOutput: AVPlayerItemVideoOutput?
    private var timer: Timer?
    private let workQueue = DispatchQueue(label: "livescopes.frame", qos: .userInitiated)
    private var lastSampleTime = CMTime.zero

    /// 目标采样宽（约 320）。帧按等比缩放，高度跟着走。
    private let targetWidth = 320

    func start(player: AVPlayer, item: AVPlayerItem) {
        stop()
        self.player = player
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: attrs)
        item.add(output)
        self.videoOutput = output
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        videoOutput = nil
        player = nil
    }

    func setFrozen(_ frozen: Bool) {
        isFrozen = frozen
    }

    private func tick() {
        guard !isFrozen,
              let player, let output = videoOutput else { return }
        let time = player.currentTime()
        guard time != lastSampleTime,
              output.hasNewPixelBuffer(forItemTime: time),
              let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return }
        lastSampleTime = time
        workQueue.async { [weak self] in
            guard let self else { return }
            guard let sampled = Self.sample(buffer: buffer, targetWidth: self.targetWidth) else { return }
            let scope = ScopeEngine.compute(rgb: sampled.rgb, width: sampled.width, height: sampled.height)
            var overlay: CGImage?
            if self.showFalseColor {
                overlay = ScopeEngine.falseColorImage(rgb: sampled.rgb, width: sampled.width, height: sampled.height)
            } else if self.showZebra {
                overlay = ScopeEngine.zebraImage(rgb: sampled.rgb, width: sampled.width, height: sampled.height)
            }
            DispatchQueue.main.async {
                self.scopeData = scope
                self.overlayImage = overlay
            }
        }
    }

    /// 把 CVPixelBuffer 采样成小尺寸 RGB 数据（BGRA → RGB，隔点取样）。
    private static func sample(buffer: CVPixelBuffer, targetWidth: Int) -> (rgb: [UInt8], width: Int, height: Int)? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let step = max(1, width / targetWidth)
        let outW = width / step
        let outH = height / step
        guard outW > 0, outH > 0 else { return nil }
        var rgb = [UInt8](repeating: 0, count: outW * outH * 3)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<outH {
            let srcY = y * step
            for x in 0..<outW {
                let srcX = x * step
                let offset = srcY * bytesPerRow + srcX * 4
                let dst = (y * outW + x) * 3
                rgb[dst] = ptr[offset + 2]     // R
                rgb[dst + 1] = ptr[offset + 1] // G
                rgb[dst + 2] = ptr[offset]     // B
            }
        }
        return (rgb, outW, outH)
    }
}
