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
/// 架构：广播扩展抓屏算示波器 → 写 App Group 共享容器（或本机回环 HTTP）
/// → 本类定时读最新图，转成 CMSampleBuffer 喂给 AVSampleBufferDisplayLayer，
/// 画中画浮在任何 App 上面。
///
/// 关键坑（参考文章第 1 节）：切后台时千万别拆画中画控制器——
/// 从 inline 自动切到画中画是在 App 开始退后台之后才完成的，
/// 切后台时拆掉控制器或源视图，小窗会在用户划回桌面那一刻直接消失。
/// 所以本类没有任何 willResignActive 时的清理逻辑，控制器一旦建好就一直留着，
/// 只在用户明确点“收起小窗”时才停。
/// 另外本类是单例：界面关掉也不释放控制器，小窗不会因为退回首页就消失。
final class FloatingScopesManager: NSObject, ObservableObject {
    static let shared = FloatingScopesManager()

    /// 画面走哪条通道：共享容器优先，打不开就走本机回环 HTTP。
    enum FrameChannel {
        case sharedContainer
        case loopback
    }

    /// 本机通道的状态（状态卡区分用）：三种情况一眼能看出来——
    /// 通道通、画面在走 / 扩展已连接、等第一帧 / 扩展没响应。
    enum LoopbackState {
        case notStarted  // 还没点抓屏
        case connecting  // 扩展已连接，等第一帧
        case flowing     // 通道通，画面在走
        case noResponse  // 扩展没响应
    }

    /// 状态卡圆点的颜色（绿 = 正常在走，琥珀 = 已连接等帧，红 = 扩展没响应，灰 = 还没开始）
    enum ChannelTone {
        case green, amber, red, grey
    }

    /// 调试图：启动参数 -TestLoopback 强制走本机通道（模拟器验证用）。
    static let testLoopback = ProcessInfo.processInfo.arguments.contains("-TestLoopback")

    /// 本机通道下，超这么久没新帧就当抓屏停了
    private static let loopbackStaleAfter: TimeInterval = 3

    /// 当前走哪条通道（悬浮页诊断行显示用）。容器打不开时自动走本机通道。
    @Published private(set) var channel: FrameChannel

    /// 本机通道当前的状态（只在 loopback 通道下有意义）
    @Published private(set) var loopbackState: LoopbackState = .notStarted

    /// 本机通道：扩展最近一次算帧失败的原因（/health 里带的，大白话）。
    /// 为空 = 没失败过，或扩展还没收到过画面样本。
    @Published private(set) var loopbackLastError = ""

    /// 最新一条建议句（本机通道下从 /health 拿；建议句不再 baked 进图里，
    /// 界面显示在预览图下方，能换行、不截断；小窗里只有示波器图，没有这句）。
    /// 共享容器那路没有 /health，拿不到建议句，就不显示。
    @Published private(set) var adviceText: String?
    /// 建议级别键：severe / notice / good（界面按它给建议句配圆点颜色）
    @Published private(set) var adviceLevel = ""

    /// 最新一帧的实时读数（本机通道下从 /metrics 拿，和取帧一起约 0.2 秒刷新一次）。
    /// 还没拿到时是 nil，仪表盘显示“等画面…”；共享容器那路没有 /metrics，拿不到。
    @Published private(set) var latestMetrics: FrameMetrics?

    /// 诊断行文案：共享容器正常 / 本机通道通、画面在走 / 扩展没响应
    /// （按 /health 的结果说：连不上 = 扩展没响应；连得上、出帧数是 0 = 扩展在跑但还没出画面）
    var channelText: String {
        switch channel {
        case .sharedContainer: return "正常"
        case .loopback:
            switch loopbackState {
            case .notStarted: return "本机通道"
            case .connecting: return "扩展在跑，但还没出画面"
            case .flowing: return "本机通道通，画面在走"
            case .noResponse: return "扩展没响应"
            }
        }
    }

    /// 诊断行圆点和文案的颜色
    var channelTone: ChannelTone {
        switch channel {
        case .sharedContainer: return .green
        case .loopback:
            switch loopbackState {
            case .notStarted: return .grey
            case .connecting: return .amber
            case .flowing: return .green
            case .noResponse: return .red
            }
        }
    }

    enum Status: Equatable {
        case idle
        case waitingBroadcast
        /// 录屏明明在跑、扩展也连上了，但第一帧还没进来。
        /// 别再显示“先点上面大按钮开始抓屏”——用户已经点了，那句话是错的。
        case waitingFirstFrame
        case broadcasting
        case pipActive
        case error(String)

        var text: String {
            switch self {
            case .idle: return "还没开始抓屏"
            case .waitingBroadcast: return "先点上面大按钮开始抓屏"
            case .waitingFirstFrame: return "扩展在跑，等第一帧画面…"
            case .broadcasting: return "抓屏中"
            case .pipActive: return "小窗已浮起来"
            case .error(let message): return message
            }
        }

        /// 是不是出错状态（带文案的 .error 有关联值，不能直接 == 比较）
        var isError: Bool {
            if case .error = self { return true }
            return false
        }
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var isBroadcasting = false
    @Published private(set) var hasFirstFrame = false
    @Published private(set) var lastFrameAt: Date?
    @Published private(set) var previewImage: UIImage?
    @Published var scopeKind: FloatingScopeKind = .readings {
        didSet { saveSelection() }
    }

    /// 画中画内容尺寸：窗口 360×270 点，4:3；喂给小窗的画面是 720×540 像素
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
    /// 本机通道：扩展 HTTP 服务所在的端口（探测到才有）
    private var loopbackPort: Int?
    /// 本机通道：正在取帧，别重叠发请求
    private var loopbackFetchInFlight = false
    /// 用户点过大抓屏按钮（扩展没响应时靠它判断：点了还没通才是真没响应）
    private var captureRequested = false
    /// 本机通道：取帧泵的滴答数，每 5 滴（约 1 秒）顺带取一次 /health 刷新建议句
    private var healthTick = 0
    private var pixelBufferPool: CVPixelBufferPool?
    private var pendingAutoStart = false

    override init() {
        // 通道在启动时定好：测试参数强制走本机通道；否则容器能打开就走容器，打不开走本机通道。
        // 容器状态装机后不会变，运行中不用再判断。
        if Self.testLoopback || BroadcastShared.sharedContainerURL() == nil {
            channel = .loopback
        } else {
            channel = .sharedContainer
        }
        super.init()
        // 读回上次选好的显示档位（旧的组合/波形值读不出来就回默认“读数”）
        let defaults = BroadcastShared.sharedDefaults()
        if let raw = defaults.string(forKey: BroadcastShared.pipScopeKindKey),
           let kind = FloatingScopeKind(rawValue: raw) {
            scopeKind = kind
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
        // 扩展正常结束抓屏时会发这个通知（Darwin 通知，不走共享容器，所以容器打不开时也能收到）：
        // 收到就把“点了抓屏”清掉，免得用户主动停了还显示“扩展没响应”。
        statusObserver.onBroadcastFinished = { [weak self] in
            self?.handleBroadcastFinished()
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
        // 共享容器打不开时走本机通道兜底，不再直接报错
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
        defaults.synchronize()
        // 容器打不开时，扩展靠本机通道读用户的选择（共享 UserDefaults 各进程不通）
        pushSelectionToExtension()
    }

    /// 把当前选的显示档位推给扩展（本机通道下才需要；端口还没探测到就先不推，
    /// 探测到端口时会立刻补推一次）。
    private func pushSelectionToExtension() {
        guard channel == .loopback, let port = loopbackPort else { return }
        LoopbackFrameClient.pushSelection(port: port, kind: scopeKind)
    }

    /// 用户点了大抓屏按钮：记下来，本机通道下靠它判断“扩展没响应”
    /// （点了、等了一会儿还连不上，才是真没响应；没点之前不报红）。
    func noteCaptureRequested() {
        captureRequested = true
    }

    /// 扩展正常结束抓屏（用户点顶部红条 → 停止）：清掉“点了抓屏”，
    /// 状态卡回到“本机通道”，别把主动停了误报成“扩展没响应”。
    private func handleBroadcastFinished() {
        isBroadcasting = false
        captureRequested = false
        pendingAutoStart = false
        adviceText = nil
        adviceLevel = ""
        latestMetrics = nil
        if channel == .loopback {
            loopbackState = .notStarted
            loopbackLastError = ""
        }
        if status == .broadcasting || status == .waitingBroadcast || status == .waitingFirstFrame {
            status = .idle
        }
    }

    // MARK: - 流程

    /// 进悬浮页就备好自动开小窗：一键式流程——用户只点大录屏按钮开始抓屏，
    /// 抓屏一来、第一帧一到，小窗自己浮起来，不用再点一次“开始悬浮小窗”。
    /// 明确点过“收起小窗”后不自动开（stopFloating 会把 pendingAutoStart 关掉）。
    func armAutoStart() {
        pendingAutoStart = true
        // 本机通道不靠共享 UserDefaults 判断是否在抓屏，靠回环里有没有新帧：
        // 进页就开泵，让泵自己判断（容器那路还是等扩展的状态通知再开泵）
        if channel == .loopback {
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
        // 本机通道：共享 UserDefaults 是各进程自己的，读到的状态永远是假的；
        // 抓屏状态改由回环新帧推导（见 pumpLoopbackTick），这里不处理。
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
        // 本机通道约 0.2 秒取一次；容器那路沿用 0.1 秒
        let interval: TimeInterval = channel == .loopback ? 0.2 : 0.1
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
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
        case .loopback:
            pumpLoopbackTick()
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
        applyFrame(uiImage, sequence: sequence)
    }

    /// 本机通道那路：不靠共享 UserDefaults（各进程不通），直接取回环里的 JPEG + 序号。
    /// 取帧是异步的（URLSession），别重叠发请求；超 3 秒没新帧就当抓屏停了。
    /// （调试 -TestLoopback 下模拟器里的测试服务每取一次序号 +1，不会判过期。）
    private func pumpLoopbackTick() {
        if !Self.testLoopback,
           isBroadcasting,
           let last = lastFrameAt,
           Date().timeIntervalSince(last) > Self.loopbackStaleAfter {
            isBroadcasting = false
            if status == .broadcasting || status == .waitingBroadcast {
                status = .idle
            }
            // 画面停了但服务还活着（比如录屏被暂停）：回到“已连接，等第一帧”
            if loopbackState == .flowing {
                loopbackState = .connecting
            }
        }
        guard !loopbackFetchInFlight else { return }
        loopbackFetchInFlight = true
        Task { [weak self] in
            guard let self = self else { return }
            // 端口还没定：先探 /health，哪个通走哪个
            if self.loopbackPort == nil {
                if let probe = await LoopbackFrameClient.probe() {
                    await MainActor.run {
                        self.loopbackPort = probe.port
                        // 扩展最近一次算帧失败的原因（没有就是空）；
                        // 连得上、样本数是 0 = 系统根本没给扩展送画面，也记一句。
                        if probe.health.samples == 0 {
                            self.loopbackLastError = "扩展没收到画面样本"
                        } else {
                            self.loopbackLastError = probe.health.lastError
                        }
                        // 建议句也一起拿过来（/health 里带的）
                        self.adviceText = probe.health.advice.isEmpty ? nil : probe.health.advice
                        self.adviceLevel = probe.health.adviceLevel
                        if self.loopbackState == .notStarted || self.loopbackState == .noResponse {
                            self.loopbackState = .connecting
                        }
                        // 连上了、还没收到帧：状态行也别再说“先点上面大按钮”——
                        // 用户已经点了，录屏也在跑，等第一帧才是实话。
                        if !self.hasFirstFrame,
                           self.status == .idle || self.status == .waitingBroadcast || self.status.isError {
                            self.status = .waitingFirstFrame
                        }
                        self.loopbackFetchInFlight = false
                        // 刚连上就把用户选的示波器种类推过去
                        self.pushSelectionToExtension()
                    }
                } else {
                    await MainActor.run {
                        self.loopbackFetchInFlight = false
                        // 点了抓屏还连不上，才是真没响应
                        if self.captureRequested {
                            self.loopbackState = .noResponse
                            if !self.hasFirstFrame {
                                self.status = .error("扩展没响应")
                            }
                        }
                    }
                }
                return
            }
            let port = self.loopbackPort!
            self.healthTick += 1
            // 每 5 滴（约 1 秒）顺带取一次 /health，刷新建议句和失败原因；
            // 读数每滴都取，和取帧并行，不互相等。
            let refreshHealth = self.healthTick % 5 == 0
            async let frameResult = LoopbackFrameClient.fetchFrame(port: port)
            async let metricsResult = LoopbackFrameClient.fetchMetrics(port: port)
            let result = await frameResult
            let metrics = await metricsResult
            let health = refreshHealth ? await LoopbackFrameClient.fetchHealth(port: port) : nil
            await MainActor.run {
                self.loopbackFetchInFlight = false
                if let health {
                    self.adviceText = health.advice.isEmpty ? nil : health.advice
                    self.adviceLevel = health.adviceLevel
                    self.loopbackLastError = health.lastError
                }
                if let metrics {
                    self.latestMetrics = metrics
                }
                switch result {
                case .frame(let data, let sequence):
                    guard sequence != self.lastSequence,
                          let image = UIImage(data: data) else {
                        // 序号没变 = 服务活着但还没新帧
                        if self.loopbackState == .notStarted || self.loopbackState == .noResponse {
                            self.loopbackState = .connecting
                        }
                        return
                    }
                    self.applyFrame(image, sequence: sequence)
                    self.loopbackState = .flowing
                case .noFrame:
                    // 服务活着，但扩展还没出第一帧
                    if self.loopbackState == .notStarted || self.loopbackState == .noResponse {
                        self.loopbackState = .connecting
                    }
                case .failed:
                    // 连不上：端口作废，下轮重新探测
                    self.loopbackPort = nil
                    if self.captureRequested {
                        self.loopbackState = .noResponse
                    }
                }
            }
        }
    }

    /// 两路共用：新帧进来 → 更新预览和“上次收到画面”，喂给画中画小窗。
    /// 本机通道那路还会顺带把“是不是在抓屏”置为真（状态不靠 UserDefaults）。
    private func applyFrame(_ uiImage: UIImage, sequence: Int) {
        lastSequence = sequence
        lastFrameAt = Date()
        previewImage = uiImage
        if channel == .loopback, !isBroadcasting {
            isBroadcasting = true
            if status == .idle || status == .waitingBroadcast || status == .waitingFirstFrame {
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

    // MARK: - CGImage → CMSampleBuffer（720×540，BGRA）

    private func makePixelBufferPool() -> CVPixelBufferPool? {
        if let pool = pixelBufferPool { return pool }
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 720,
            kCVPixelBufferHeightKey as String: 540,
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
            width: 720, height: 540,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 720, height: 540))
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
