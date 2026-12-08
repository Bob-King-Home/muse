import AVFoundation
import Combine
import CoreGraphics
import Foundation

/// 直播间调试最要的几个实时数字：分辨率、帧率、码率、丢帧、卡不卡。
/// 只读 AVPlayerItem 自带的数据（视频轨 + accessLog），不接音频、不额外拉流。
struct SignalStats {
    var hasData = false
    /// 视频轨尺寸，如 1080×1920（竖屏直播宽高就是反的）
    var resolution: CGSize?
    /// 视频轨标称帧率
    var frameRate: Double?
    /// 实测码率（Mbps，取 accessLog 最近一条的 observedBitrate，没有就用 indicatedBitrate）
    var bitrateMbps: Double?
    /// accessLog 最近一条的丢帧数
    var droppedFrames = 0
    /// 正在播但缓冲跟不上（播着播着卡住）
    var stalled = false
    /// 最短边 ≥1080 算 1080p 档：这个档码率低于 2Mbps，全景就容易糊。
    /// 注意是“最短边”：竖屏 1080×1920 的 1080 是宽，横屏 1920×1080 的 1080 是高；
    /// 720×1280 的最短边是 720，是 720p 档，不按这个阈值报。
    var is1080pClass: Bool {
        guard let resolution else { return false }
        return min(resolution.width, resolution.height) >= 1080
    }

    var resolutionText: String? {
        guard let resolution else { return nil }
        return "\(Int(resolution.width))×\(Int(resolution.height))"
    }

    var frameRateText: String? {
        guard let frameRate, frameRate > 0 else { return nil }
        return "\(Int(frameRate.rounded()))fps"
    }

    var bitrateText: String? {
        guard let bitrateMbps, bitrateMbps > 0 else { return nil }
        return String(format: "%.1fMbps", bitrateMbps)
    }
}

/// 约 2 秒读一次播放器状态。只读、不改播放；读不到就留空，不报错、不崩。
final class StatsCollector: ObservableObject {
    @Published private(set) var stats = SignalStats()

    private weak var player: AVPlayer?
    private weak var item: AVPlayerItem?
    private var timer: Timer?

    func start(player: AVPlayer, item: AVPlayerItem) {
        stop()
        self.player = player
        self.item = item
        refresh()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        player = nil
        item = nil
    }

    /// 1080p 档码率低于 2Mbps：全景容易糊，顺带给建议面板加一句。
    func lowBitrateAdvice() -> ScopeAdvice? {
        let s = stats
        guard s.hasData, s.is1080pClass,
              let mbps = s.bitrateMbps, mbps > 0, mbps < 2.0 else { return nil }
        return ScopeAdvice(
            level: .notice,
            text: String(format: "码率偏低（%.1f Mbps），全景容易糊", mbps)
        )
    }

    private func refresh() {
        guard let item else { return }
        var s = SignalStats()

        // 分辨率 + 帧率：视频轨自带的参数
        if let track = item.asset.tracks(withMediaType: .video).first {
            var size = track.naturalSize
            // 竖屏流的 naturalSize 可能是横着的，preferredTransform 带 90° 旋转就换一下
            let t = track.preferredTransform
            if abs(t.b) > 0.5 || abs(t.c) > 0.5 {
                size = CGSize(width: size.height, height: size.width)
            }
            if size.width > 0, size.height > 0 {
                s.resolution = size
            }
            if track.nominalFrameRate > 0 {
                s.frameRate = Double(track.nominalFrameRate)
            }
        }

        // 码率 + 丢帧：accessLog 最近一条
        if let event = item.accessLog()?.events.last {
            let bits = event.observedBitrate > 0 ? event.observedBitrate : event.indicatedBitrate
            if bits > 0 {
                s.bitrateMbps = bits / 1_000_000
            }
            s.droppedFrames = event.numberOfDroppedVideoFrames
        }

        // 卡顿：正在播，但缓冲空了或跟不上
        if let player, player.rate > 0 {
            s.stalled = item.isPlaybackBufferEmpty || !item.isPlaybackLikelyToKeepUp
        }

        s.hasData = s.resolution != nil || s.bitrateMbps != nil
        stats = s
    }
}
