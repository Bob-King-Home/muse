import AVFoundation
import AVKit
import Combine
import QuartzCore
import UIKit

/// 画中画小窗的载体：layer 是 AVSampleBufferDisplayLayer，直接吃 CMSampleBuffer。
final class SampleBufferVideoCallView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var sampleBufferDisplayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        sampleBufferDisplayLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        sampleBufferDisplayLayer.videoGravity = .resizeAspect
    }
}

/// 悬浮示波器管理器：画中画小窗 + 读扩展算好的示波器图喂给小窗。
/// 架构：广播扩展抓屏算示波器 → 写 App Group 共享容器 → 本类定时读最新图，
/// 转成 CMSampleBuffer 喂给 AVSampleBufferDisplayLayer，画中画浮在任何 App 上面。
///
/// 关键坑（参考文章第 1 节）：切后台时千万别拆画中画控制器——
/// 从 inline 自动切到画中画是在 App 开始退后台之后才完成的，
/// 切后台时拆掉控制器或源视图，小窗会在用户划回桌面那一刻直接消失。
/// 所以本类没有任何 willResignActive 时的清理逻辑，控制器一旦建好就一直留着，
/// 只在用户明确点“收起小窗”时才停。
/// 另外本类是单例：界面关掉也不释放控制器，小窗不会因为退回首页就消失。
final class FloatingScopesManager: NSObject, ObservableObject {
    static let shared = FloatingScopesManager()

    /// 画面走哪条通道：共享容器优先，打不开就走剪贴板。
    enum FrameChannel {
        case sharedContainer
        case pasteboard
    }

    /// 调试图：启动参数 -TestPasteboardFrame 强制走剪贴板通道（模拟器验证用）。
    static let testPasteboardFrame = ProcessInfo.processInfo.arguments.contains("-TestPasteboardFrame")

    /// 剪贴板通道下，超这么久没新帧就当抓屏停了
    private static let pasteboardStaleAfter: TimeInterval = 3

    /// 当前走哪条通道（悬浮页诊断行显示用）。容器打不开时自动走剪贴板。
    @Published private(set) var channel: FrameChannel

    /// 诊断行文案：共享容器正常 / 走剪贴板通道
    var channelText: String {
        switch channel {
        case .sharedContainer: return "正常"
        case .pasteboard: return "走剪贴板通道"
        }
    }

    enum Status: Equatable {
        case idle
        case waitingBroadcast
        case broadcasting
        case pipActive
        case error(String)

        var text: String {
            switch self {
            case .idle: return "还没开始抓屏"
            case .waitingBroadcast: return "先点上面大按钮开始抓屏"
            case .broadcasting: return "抓屏中"
            case .pipActive: return "小窗已浮起来"
            case .error(let message): return message
            }
        }
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var isBroadcasting = false
    @Published private(set) var hasFirstFrame = false
    @Published private(set) var lastFrameAt: Date?
    @Published private(set) var previewImage: UIImage?
    @Published var scopeKind: FloatingScopeKind = .combo {
        didSet { saveSelection() }
    }
    @Published var waveformMode: FloatingWaveformMode = .luma {
        didSet { saveSelection() }
    }

    /// 画中画内容尺寸：480×360 的图，4:3
    static let pipContentSize = CGSize(width: 360, height: 270)

    private let statusObserver = BroadcastStatusObserver()
    private var cancellables = Set<AnyCancellable>()
    private var pipController: AVPictureInPictureController?
    private var callVC: AVPictureInPictureVideoCallViewController?
    private var contentView: SampleBufferVideoCallView?
    private var sourceView: UIView?
    private var pipPossibleObservation: NSKeyValueObservation?
    private var pumpTimer: Timer?
    private var lastSequence = -1
    private var lastPasteboardSequence = -1
    private var pixelBufferPool: CVPixelBufferPool?
    private var pendingAutoStart = false

    override init() {
        // 通道在启动时定好：测试参数强制走剪贴板；否则容器能打开就走容器，打不开走剪贴板。
        // 容器状态装机后不会变，运行中不用再判断。
        if Self.testPasteboardFrame || BroadcastShared.sharedContainerURL() == nil {
            channel = .pasteboard
        } else {
            channel = .sharedContainer
        }
        super.init()
        // 读回上次选好的示波器种类
        let defaults = BroadcastShared.sharedDefaults()
        if let raw = defaults.string(forKey: BroadcastShared.pipScopeKindKey),
           let kind = FloatingScopeKind(rawValue: raw) {
            scopeKind = kind
        }
        if let raw = defaults.string(forKey: BroadcastShared.pipWaveformModeKey),
           let mode = FloatingWaveformMode(rawValue: raw) {
            waveformMode = mode
        }
        statusObserver.$isBroadcasting
            .receive(on: DispatchQueue.main)
            .sink { [weak self] broadcasting in
                self?.handleBroadcastChange(broadcasting)
            }
            .store(in: &cancellables)
        statusObserver.onFrameUpdate = { [weak self] in
            self?.pumpTick()
        }
    }

    deinit {
        pumpTimer?.invalidate()
        pipPossibleObservation?.invalidate()
    }

    // MARK: - 源视图（画中画退回来的落点，放在界面里）

    /// FloatingScopesView 里的 UIViewRepresentable 调这个拿源视图（只建一次）。
    func ensureSourceView() -> UIView {
        if let sourceView { return sourceView }
        let view = UIView()
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        self.sourceView = view
        return view
    }

    /// 建画中画控制器（只建一次）。源视图必须已经在界面里。
    func prepareIfNeeded() {
        guard pipController == nil else { return }
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            status = .error("这台设备不支持画中画")
            return
        }
        guard let sourceView else { return }
        let callVC = AVPictureInPictureVideoCallViewController()
        callVC.preferredContentSize = Self.pipContentSize
        let contentView = SampleBufferVideoCallView()
        contentView.translatesAutoresizingMaskIntoConstraints = false
        callVC.view.addSubview(contentView)
        NSLayoutConstraint.activate([
            contentView.leadingAnchor.constraint(equalTo: callVC.view.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: callVC.view.trailingAnchor),
            contentView.topAnchor.constraint(equalTo: callVC.view.topAnchor),
            contentView.bottomAnchor.constraint(equalTo: callVC.view.bottomAnchor),
        ])
        let contentSource = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView: sourceView,
            contentViewController: callVC
        )
        let controller = AVPictureInPictureController(contentSource: contentSource)
        controller.delegate = self
        // 退后台时自动从 inline 切到画中画（配合“切后台不拆控制器”一起用）
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        self.callVC = callVC
        self.contentView = contentView
        self.pipController = controller
        // 共享容器打不开时走剪贴板通道兜底，不再直接报错
        // （以前这里报“共享容器打不开，悬浮可能没画面”；现在有兜底路，不用报）
        // 等画中画就绪再开（参考文章第 2 节：没就绪就调 start 会静默失败）
        pipPossibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, _ in
            self?.maybeAutoStart()
        }
    }

    // MARK: - 选择（写进共享容器，扩展每帧都读）

    private func saveSelection() {
        let defaults = BroadcastShared.sharedDefaults()
        defaults.set(scopeKind.rawValue, forKey: BroadcastShared.pipScopeKindKey)
        defaults.set(waveformMode.rawValue, forKey: BroadcastShared.pipWaveformModeKey)
        defaults.synchronize()
        // 容器打不开时，扩展靠剪贴板读用户的选择（共享 UserDefaults 各进程不通）
        BroadcastPasteboard.writeSelection(kind: scopeKind, mode: waveformMode)
    }

    // MARK: - 流程

    /// 进悬浮页就备好自动开小窗：一键式流程——用户只点大录屏按钮开始抓屏，
    /// 抓屏一来、第一帧一到，小窗自己浮起来，不用再点一次“开始悬浮小窗”。
    /// 明确点过“收起小窗”后不自动开（stopFloating 会把 pendingAutoStart 关掉）。
    func armAutoStart() {
        pendingAutoStart = true
        // 剪贴板通道不靠共享 UserDefaults 判断是否在抓屏，靠剪贴板里有没有新帧：
        // 进页就开泵，让泵自己判断（容器那路还是等扩展的状态通知再开泵）
        if channel == .pasteboard {
            startPump()
        }
    }

    /// 用户点了“开始悬浮小窗”（次要操作）。
    func startFloating() {
        prepareIfNeeded()
        if isBroadcasting {
            if hasFirstFrame {
                maybeAutoStart()
            } else {
                // 已在抓屏但第一帧还没进来，等帧到了自动开
                pendingAutoStart = true
            }
        } else {
            // 还没开始录屏：先等用户去录屏选择器里开始，帧到了自动开小窗
            pendingAutoStart = true
            status = .waitingBroadcast
        }
    }

    /// 用户点了“收起小窗”（只停画中画，不停录屏）。
    func stopFloating() {
        pendingAutoStart = false
        pipController?.stopPictureInPicture()
        if status == .pipActive {
            status = isBroadcasting ? .broadcasting : .idle
        }
    }

    private func handleBroadcastChange(_ broadcasting: Bool) {
        // 剪贴板通道：共享 UserDefaults 是各进程自己的，读到的状态永远是假的；
        // 抓屏状态改由剪贴板新帧推导（见 pumpPasteboardTick），这里不处理。
        guard channel == .sharedContainer else { return }
        isBroadcasting = broadcasting
        if broadcasting {
            startPump()
            if status == .idle || status == .waitingBroadcast {
                status = .broadcasting
            }
            maybeAutoStart()
        } else {
            stopPump()
            pendingAutoStart = false
            if status == .broadcasting || status == .waitingBroadcast {
                status = .idle
            }
            // 画中画如果还开着，系统会自己收掉；状态由 delegate 回调修正
        }
    }

    private func maybeAutoStart() {
        // KVO 回调不一定在主线程，画中画的操作必须回主线程
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // onAppear 可能跑在预览渲染（源视图就绪）之前，控制器还没建出来：
            // 这里再补建一次，源视图就绪后就能建，首帧到了直接开小窗。
            self.prepareIfNeeded()
            guard self.pendingAutoStart,
                  self.isBroadcasting,
                  self.hasFirstFrame,
                  let controller = self.pipController,
                  controller.isPictureInPicturePossible,
                  !controller.isPictureInPictureActive else { return }
            self.pendingAutoStart = false
            controller.startPictureInPicture()
        }
    }

    // MARK: - 读帧泵（定时读共享容器里的最新 PNG，喂给画中画）

    private func startPump() {
        stopPump()
        lastSequence = -1
        lastPasteboardSequence = -1
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.pumpTick()
        }
        RunLoop.main.add(timer, forMode: .common)
        pumpTimer = timer
    }

    private func stopPump() {
        pumpTimer?.invalidate()
        pumpTimer = nil
    }

    private func pumpTick() {
        switch channel {
        case .sharedContainer:
            pumpContainerTick()
        case .pasteboard:
            pumpPasteboardTick()
        }
    }

    /// 容器那路：靠共享 UserDefaults 的序号认新帧，读容器里的 PNG。
    private func pumpContainerTick() {
        guard isBroadcasting else { return }
        let defaults = BroadcastShared.sharedDefaults()
        let sequence = defaults.integer(forKey: BroadcastShared.frameSequenceKey)
        guard sequence > 0, sequence != lastSequence else { return }
        guard let url = BroadcastShared.sharedContainerURL()?.appendingPathComponent(BroadcastShared.frameFileName),
              let data = try? Data(contentsOf: url),
              let uiImage = UIImage(data: data) else { return }
        applyFrame(uiImage, sequence: sequence, fromPasteboard: false)
    }

    /// 剪贴板那路：不靠共享 UserDefaults（各进程不通），直接读剪贴板里的 JPEG + 序号。
    /// 扩展停了之后剪贴板里还会留着最后一帧，所以不能只看“有没有帧”，
    /// 要看“新帧来没来”：超 3 秒没新帧就当抓屏停了。
    /// （调试图 -TestPasteboardFrame 下只有一张静态测试帧，不判过期。）
    private func pumpPasteboardTick() {
        if !Self.testPasteboardFrame,
           isBroadcasting,
           let last = lastFrameAt,
           Date().timeIntervalSince(last) > Self.pasteboardStaleAfter {
            isBroadcasting = false
            if status == .broadcasting || status == .waitingBroadcast {
                status = .idle
            }
        }
        guard let frame = BroadcastPasteboard.readFrame(),
              frame.sequence != lastPasteboardSequence else { return }
        applyFrame(frame.image, sequence: frame.sequence, fromPasteboard: true)
    }

    /// 两路共用：新帧进来 → 更新预览和“上次收到画面”，喂给画中画小窗。
    /// 剪贴板那路还会顺带把“是不是在抓屏”置为真（状态不靠 UserDefaults）。
    private func applyFrame(_ uiImage: UIImage, sequence: Int, fromPasteboard: Bool) {
        lastSequence = sequence
        lastPasteboardSequence = sequence
        lastFrameAt = Date()
        previewImage = uiImage
        if fromPasteboard, !isBroadcasting {
            isBroadcasting = true
            if status == .idle || status == .waitingBroadcast {
                status = .broadcasting
            }
        }
        if !hasFirstFrame {
            hasFirstFrame = true
            maybeAutoStart()
        }
        guard let cgImage = uiImage.cgImage else { return }
        enqueue(image: cgImage)
    }

    private func enqueue(image: CGImage) {
        guard let layer = contentView?.sampleBufferDisplayLayer,
              layer.isReadyForMoreMediaData,
              let sampleBuffer = makeSampleBuffer(from: image) else { return }
        layer.enqueue(sampleBuffer)
    }

    // MARK: - CGImage → CMSampleBuffer（480×360，BGRA）

    private func makePixelBufferPool() -> CVPixelBufferPool? {
        if let pool = pixelBufferPool { return pool }
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 480,
            kCVPixelBufferHeightKey as String: 360,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        var pool: CVPixelBufferPool?
        let result = CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
        guard result == kCVReturnSuccess, let pool else { return nil }
        pixelBufferPool = pool
        return pool
    }

    private func makeSampleBuffer(from image: CGImage) -> CMSampleBuffer? {
        guard let pool = makePixelBufferPool() else { return nil }
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer) == kCVReturnSuccess,
              let pb = pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(pb),
            width: 480, height: 360,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 480, height: 360))
        var formatDescription: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &formatDescription
        ) == noErr, let formatDescription else { return nil }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 10),
            presentationTimeStamp: CMTime(seconds: CACurrentMediaTime(), preferredTimescale: 600),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pb, dataReady: true,
            makeDataReadyCallback: nil, refcon: nil,
            formatDescription: formatDescription, sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        ) == noErr else { return nil }
        return sampleBuffer
    }
}

// MARK: - AVPictureInPictureControllerDelegate

extension FloatingScopesManager: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        status = .pipActive
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        if status == .pipActive {
            status = isBroadcasting ? .broadcasting : .idle
        }
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        pendingAutoStart = false
        status = .error("小窗没能浮起来，回来重试一次")
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {}
}
