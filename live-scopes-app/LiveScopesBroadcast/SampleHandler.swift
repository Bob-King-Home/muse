import CoreImage
import CoreVideo
import ReplayKit
import UIKit
import Vision

/// 广播扩展：抓整个手机屏幕的画面，算示波器，写进 App Group 共享容器。
///
/// 内存限制很严（扩展进程只有几十 MB），所以：
/// - 最多每 0.2 秒处理一帧（约 5fps），忙就跳过；
/// - 帧先下采样到 320 宽再算；
/// - 每帧都用 autoreleasepool 包起来，不存大图，只写一张 720×540 的示波器图。
final class SampleHandler: RPBroadcastSampleHandler {

    private let workQueue = DispatchQueue(label: "livescopes.broadcast", qos: .userInitiated)
    private let busyLock = NSLock()
    private var busy = false
    private var lastProcessTime = Date.distantPast
    private let minInterval: TimeInterval = 0.2
    private var sequence = 0
    /// 人脸检测节流：约 1 秒跑一次，中间用上次的框（人脸 1 秒内挪不了多远）。
    /// 框是采样图里的像素坐标；没找到人脸就是 nil，读数里老实写“没找到人脸”。
    private var lastFaceCheck = Date.distantPast
    private let faceCheckInterval: TimeInterval = 1.0
    private var lastFaceRect: CGRect?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        // 本机通道：扩展在 127.0.0.1 起 HTTP 服务，主 App 用 HTTP 取帧
        _ = LoopbackFrameServer.shared.start()
        setBroadcasting(true)
    }

    override func broadcastPaused() {
        setBroadcasting(false)
    }

    override func broadcastResumed() {
        setBroadcasting(true)
    }

    override func broadcastFinished() {
        // 本机通道的服务跟着扩展一起停；主 App 下次取帧连不上就知道扩展没了
        LoopbackFrameServer.shared.stop()
        setBroadcasting(false)
        // 告诉主 App“用户主动停了”，别把主动停误报成“扩展没响应”
        // （Darwin 通知不走共享容器，容器打不开时也能收到）
        BroadcastShared.postNotification(BroadcastShared.broadcastFinished)
        // 删掉最后一帧，免得主 App 拿旧图当新画面
        if let url = BroadcastShared.sharedContainerURL()?.appendingPathComponent(BroadcastShared.frameFileName) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func setBroadcasting(_ value: Bool) {
        let defaults = BroadcastShared.sharedDefaults()
        defaults.set(value, forKey: BroadcastShared.isBroadcastingKey)
        defaults.synchronize()
        BroadcastShared.postNotification(BroadcastShared.broadcastStateDidChange)
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        // 先数样本再判断：就算后面被节流拦了，/health 里也能看到系统有没有在送画面。
        // （v2.1 真机定位：广播在跑、扩展活着，但 App 一帧都没收到——
        //  要分清是“系统没送样本”还是“算帧被拦了”，就靠这个数。）
        LoopbackFrameServer.shared.noteSample(video: sampleBufferType == .video)
        // 只要画面，不要声音
        guard sampleBufferType == .video else { return }
        let now = Date()
        guard now.timeIntervalSince(lastProcessTime) >= minInterval else { return }
        busyLock.lock()
        guard !busy else { busyLock.unlock(); return }
        busy = true
        busyLock.unlock()
        lastProcessTime = now
        workQueue.async { [weak self] in
            defer {
                self?.busyLock.lock()
                self?.busy = false
                self?.busyLock.unlock()
            }
            autoreleasepool {
                self?.processFrame(sampleBuffer)
            }
        }
    }

    private func processFrame(_ sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            // 拿不到画面像素：记一句，/health 里能看到
            LoopbackFrameServer.shared.noteError("拿不到画面像素")
            return
        }
        guard let sampled = Self.sample(buffer: pixelBuffer, targetWidth: 320) else {
            let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
            LoopbackFrameServer.shared.noteError("画面格式不对（\(Self.fourCCString(format))）")
            return
        }
        let faceRect = detectFaceRect(rgb: sampled.rgb, width: sampled.width, height: sampled.height)
        let scope = ScopeEngine.compute(rgb: sampled.rgb, width: sampled.width, height: sampled.height, faceRect: faceRect)
        // 智能建议：纯规则算一下，O(1) 的标量判断，扩展里负担忽略不计
        let topAdvice = ScopeAdvisor.analyze(data: scope).first
        let defaults = BroadcastShared.sharedDefaults()
        var kind = FloatingScopeKind(rawValue: defaults.string(forKey: BroadcastShared.pipScopeKindKey) ?? "") ?? .readings
        // 容器打不开（SideStore 重签去掉了 App Groups）时，共享 UserDefaults 也是各进程自己的，
        // 用户在悬浮页选的显示档位传不过来，改走本机通道读
        // （主 App 每次改选择都会推到扩展的 /selection 上）
        if BroadcastShared.sharedContainerURL() == nil {
            kind = LoopbackFrameServer.shared.currentSelection()
        }
        guard let cgImage = ScopeImageRenderer.render(data: scope, kind: kind) else {
            LoopbackFrameServer.shared.noteError("画不出示波器图")
            return
        }
        guard let png = UIImage(cgImage: cgImage).pngData() else {
            LoopbackFrameServer.shared.noteError("图片编码失败")
            return
        }
        // 序号：每算出一帧 +1，两条通道共用同一个序号
        sequence += 1
        let currentSequence = sequence
        // 原路：共享容器能写就写
        if let dir = BroadcastShared.sharedContainerURL() {
            do {
                try png.write(to: dir.appendingPathComponent(BroadcastShared.frameFileName), options: [.atomic])
                defaults.set(currentSequence, forKey: BroadcastShared.frameSequenceKey)
                defaults.set(Date().timeIntervalSince1970, forKey: BroadcastShared.frameUpdatedAtKey)
                defaults.synchronize()
                BroadcastShared.postNotification(BroadcastShared.frameDidUpdate)
            } catch {
                // 写失败就跳过这帧，别崩
            }
        }
        // 本机通道：画面压成 JPEG 存在扩展的 HTTP 服务里，等主 App 来取。
        // （不用任何权限，免费证书也能用；容器被重签去掉时靠它传画面。）
        // 建议句也一起存下，走 /health 给主 App——不再 baked 进图里，
        // 主 App 显示在预览图下方的正常文字里，能换行、不截断。
        // 编码失败也只跳过这帧，别崩扩展。
        if let jpeg = BroadcastLoopback.jpegData(from: cgImage) {
            LoopbackFrameServer.shared.updateFrame(
                jpeg: jpeg, sequence: currentSequence,
                advice: topAdvice?.text ?? "", adviceLevel: topAdvice?.level.key ?? "",
                metrics: FrameMetrics(sequence: currentSequence, data: scope)
            )
        }
    }

    // MARK: - 人脸检测（Vision，约 1 秒跑一次，跑在 320 宽采样图上，轻）

    /// 最大人脸在采样图里的像素坐标；节流期内直接返回上次的框。
    /// 找不到人脸返回 nil（读数里写“没找到人脸”，不编数）。
    private func detectFaceRect(rgb: [UInt8], width: Int, height: Int) -> CGRect? {
        let now = Date()
        guard now.timeIntervalSince(lastFaceCheck) >= faceCheckInterval else { return lastFaceRect }
        lastFaceCheck = now
        guard let cgImage = Self.cgImage(from: rgb, width: width, height: height) else {
            lastFaceRect = nil
            return nil
        }
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            lastFaceRect = nil
            return nil
        }
        let faces = (request.results as? [VNFaceObservation]) ?? []
        // 取最大的一张脸（直播间里主播的脸通常最大；评论区小头像不会抢过它）
        guard let biggest = faces.max(by: { $0.boundingBox.width * $0.boundingBox.height
                                            < $1.boundingBox.width * $1.boundingBox.height }) else {
            lastFaceRect = nil
            return nil
        }
        // Vision 的框是归一化坐标、左下角原点；采样图是左上角原点，y 要翻一下
        let box = biggest.boundingBox
        let rect = CGRect(
            x: box.minX * CGFloat(width),
            y: (1 - box.maxY) * CGFloat(height),
            width: box.width * CGFloat(width),
            height: box.height * CGFloat(height)
        )
        lastFaceRect = rect
        return rect
    }

    /// 采样 RGB 数组转 CGImage（24 位 RGB，给 Vision 用）。
    private static func cgImage(from rgb: [UInt8], width: Int, height: Int) -> CGImage? {
        let data = Data(rgb)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width, height: height,
            bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: width * 3,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    // MARK: - 采样（BGRA 和 420YpCbCr 双平面都处理，录屏给哪种格式都不怕）

    private static func sample(buffer: CVPixelBuffer, targetWidth: Int) -> (rgb: [UInt8], width: Int, height: Int)? {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let step = max(1, width / targetWidth)
        let outW = width / step
        let outH = height / step
        guard outW > 0, outH > 0 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        var rgb = [UInt8](repeating: 0, count: outW * outH * 3)
        if format == kCVPixelFormatType_32BGRA {
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
            let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<outH {
                for x in 0..<outW {
                    let offset = (y * step) * bytesPerRow + (x * step) * 4
                    let dst = (y * outW + x) * 3
                    rgb[dst] = ptr[offset + 2]     // R
                    rgb[dst + 1] = ptr[offset + 1] // G
                    rgb[dst + 2] = ptr[offset]     // B
                }
            }
        } else if format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                    || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange {
            guard let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
                  let cBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
            let yRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            let cRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            let yPtr = yBase.assumingMemoryBound(to: UInt8.self)
            let cPtr = cBase.assumingMemoryBound(to: UInt8.self)
            let fullRange = (format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
            for y in 0..<outH {
                for x in 0..<outW {
                    let srcX = x * step
                    let srcY = y * step
                    let yy = Float(yPtr[srcY * yRow + srcX])
                    let cb = Float(cPtr[(srcY / 2) * cRow + (srcX / 2) * 2])
                    let cr = Float(cPtr[(srcY / 2) * cRow + (srcX / 2) * 2 + 1])
                    let r, g, b: Float
                    if fullRange {
                        r = yy + 1.402 * (cr - 128)
                        g = yy - 0.344136 * (cb - 128) - 0.714136 * (cr - 128)
                        b = yy + 1.772 * (cb - 128)
                    } else {
                        let yScaled = (yy - 16) * (255.0 / 219.0)
                        r = yScaled + 1.596 * (cr - 128)
                        g = yScaled - 0.391 * (cb - 128) - 0.813 * (cr - 128)
                        b = yScaled + 2.018 * (cb - 128)
                    }
                    let dst = (y * outW + x) * 3
                    rgb[dst] = UInt8(max(0, min(255, r)))
                    rgb[dst + 1] = UInt8(max(0, min(255, g)))
                    rgb[dst + 2] = UInt8(max(0, min(255, b)))
                }
            }
        } else {
            // 没见过的格式：走 CoreImage 转一次 BGRA 再采样（系统升级换格式也不怕）。
            // 只在未知格式时走，常见格式还是走上面两条快路；转不出来返回 nil。
            return sampleViaCoreImage(buffer: buffer, targetWidth: targetWidth)
        }
        return (rgb, outW, outH)
    }

    /// 像素格式的 FourCC（比如 420v），记进 /health 方便定位。
    private static func fourCCString(_ format: OSType) -> String {
        let bytes: [UInt8] = [
            UInt8((format >> 24) & 0xFF),
            UInt8((format >> 16) & 0xFF),
            UInt8((format >> 8) & 0xFF),
            UInt8(format & 0xFF),
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "\(format)"
    }

    /// 未知像素格式的兜底：CoreImage 转成 BGRA 再采样。
    /// 懒创建，只在未知格式时用一次；转不出来返回 nil。
    private static let ciContext = CIContext(options: nil)

    private static func sampleViaCoreImage(buffer: CVPixelBuffer, targetWidth: Int) -> (rgb: [UInt8], width: Int, height: Int)? {
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let step = max(1, width / targetWidth)
        let outW = width / step
        let outH = height / step
        guard outW > 0, outH > 0 else { return nil }
        let scaled = CIImage(cvPixelBuffer: buffer).transformed(by: CGAffineTransform(
            scaleX: CGFloat(outW) / CGFloat(width),
            y: CGFloat(outH) / CGFloat(height)
        ))
        guard let cgImage = ciContext.createCGImage(
            scaled, from: CGRect(x: 0, y: 0, width: outW, height: outH)) else { return nil }
        // 画进已知格式的 RGBA 上下文，再按固定格式读 RGB
        var rgba = [UInt8](repeating: 0, count: outW * outH * 4)
        guard let ctx = CGContext(
            data: &rgba, width: outW, height: outH, bitsPerComponent: 8,
            bytesPerRow: outW * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        var rgb = [UInt8](repeating: 0, count: outW * outH * 3)
        for i in 0..<(outW * outH) {
            rgb[i * 3] = rgba[i * 4]
            rgb[i * 3 + 1] = rgba[i * 4 + 1]
            rgb[i * 3 + 2] = rgba[i * 4 + 2]
        }
        return (rgb, outW, outH)
    }
}
