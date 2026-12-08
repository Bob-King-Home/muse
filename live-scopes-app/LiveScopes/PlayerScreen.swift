import AVFoundation
import Combine
import SwiftUI

/// 播放器 ViewModel：管 AVPlayer、取帧、面板状态。
final class PlayerViewModel: ObservableObject {
    let stream: ResolvedStream
    let player: AVPlayer
    let grabber = FrameGrabber()
    /// 信号统计：分辨率 / 帧率 / 码率 / 丢帧 / 卡顿，约 2 秒刷新一次
    let stats = StatsCollector()
    /// 画中画浮窗：示波器合进画面，用系统小窗浮在任何 App 上面（不需要录屏扩展）
    let pip = PiPScopeManager()
    /// 视频通话画中画浮窗（新试验）：播放器 + 示波器 UIView 直接进系统小窗，不经过合成
    let videoCallPip = VideoCallPiPManager()
    /// 播放器画面的 AVPlayerLayer（画中画控制器要挂在它上面）
    let layerStore = PlayerLayerStore()

    private var cancellables = Set<AnyCancellable>()

    @Published var panels: [PanelState] = []
    @Published var showFalseColor = false {
        didSet {
            grabber.showFalseColor = showFalseColor
            if showFalseColor { showZebra = false }
        }
    }
    @Published var showZebra = false {
        didSet {
            grabber.showZebra = showZebra
            if showZebra { showFalseColor = false }
        }
    }
    @Published var isFrozen = false {
        didSet { grabber.setFrozen(isFrozen) }
    }
    @Published var loadError: String?

    init(stream: ResolvedStream) {
        self.stream = stream
        let player = AVPlayer()
        self.player = player
        // 取帧器是嵌套的 ObservableObject，它的 @Published 变化要转发出来界面才会刷新
        grabber.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // 信号统计同理
        stats.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // 画中画同理：开关状态 / 小窗状态变了界面要刷新
        pip.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // 视频通话画中画同理
        videoCallPip.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // 新一帧示波器数据来了，画中画开着就画进底条（里面有节流，约 6fps）
        grabber.$scopeData
            .compactMap { $0 }
            .sink { [weak self] data in self?.pip.updateOverlay(data: data) }
            .store(in: &cancellables)
        // 新试验的浮窗同理：开着就把底条图贴到小窗里
        grabber.$scopeData
            .compactMap { $0 }
            .sink { [weak self] data in self?.videoCallPip.updateOverlay(data: data) }
            .store(in: &cancellables)
        if let url = URL(string: stream.url) {
            let item = AVPlayerItem(url: url)
            player.replaceCurrentItem(with: item)
            grabber.start(player: player, item: item)
            stats.start(player: player, item: item)
            player.play()
        } else {
            loadError = "这个播放地址打不开"
        }
    }

    deinit {
        player.pause()
        grabber.stop()
        stats.stop()
        // 界面没走 onDisappear 就被释放时，也要把小窗关掉、把合成撤掉
        let pip = self.pip
        DispatchQueue.main.async { pip.disable() }
        let vcpip = self.videoCallPip
        DispatchQueue.main.async { vcpip.disable() }
    }

    /// 画中画浮窗开关：开 = 示波器合进画面 + 小窗浮起来；关 = 回到普通播放器
    func togglePiP() {
        pip.attach(playerLayer: layerStore.layer)
        pip.setEnabled(!pip.isEnabled, player: player)
    }

    /// 视频通话画中画浮窗开关（新试验）：开 = 播放器 + 示波器直接进系统小窗。
    /// 两个浮窗同时只能开一个：开新的就先关合成路线的。
    func toggleVideoCallPiP() {
        if videoCallPip.isEnabled {
            videoCallPip.setEnabled(false, player: player)
        } else {
            pip.disable()
            videoCallPip.setEnabled(true, player: player)
        }
    }

    /// 达芬奇式预设布局：波形在下、矢量在右、直方图在左上。
    func applyDaVinciLayout(screenSize: CGSize) {
        let w = screenSize.width
        let h = screenSize.height
        panels = [
            PanelState(kind: .waveform, offset: CGSize(width: 8, height: h - 190 - 76), size: CGSize(width: w - 16, height: 190)),
            PanelState(kind: .vectorscope, offset: CGSize(width: w - 208, height: 96), size: CGSize(width: 200, height: 200)),
            PanelState(kind: .histogram, offset: CGSize(width: 8, height: 96), size: CGSize(width: 200, height: 150)),
        ]
    }

    func addPanel(kind: ScopeKind, screenSize: CGSize) {
        let count = panels.count
        let offset = CGSize(width: 20 + CGFloat(count % 3) * 40, height: 300 + CGFloat(count % 3) * 50)
        let size: CGSize
        switch kind {
        case .waveform: size = CGSize(width: min(screenSize.width - 16, 340), height: 180)
        case .vectorscope: size = CGSize(width: 210, height: 210)
        case .histogram: size = CGSize(width: 220, height: 150)
        }
        panels.append(PanelState(kind: kind, offset: offset, size: size))
    }

    func removePanel(id: UUID) {
        panels.removeAll { $0.id == id }
    }
}

// MARK: - 播放器界面

struct PlayerScreen: View {
    let stream: ResolvedStream
    @StateObject private var viewModel: PlayerViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var playFailedMessage: String?

    /// 智能建议：约每秒按最新一帧刷新一次
    @State private var advice: [ScopeAdvice] = []
    @State private var showAdvicePanel = true
    @State private var adviceTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(stream: ResolvedStream) {
        self.stream = stream
        _viewModel = StateObject(wrappedValue: PlayerViewModel(stream: stream))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()

                // 直播画面
                PlayerView(player: viewModel.player, layerStore: viewModel.layerStore)
                    .ignoresSafeArea()

                // 伪彩色 / 斑马纹叠加层（和画面同比例缩放）
                if let cg = viewModel.grabber.overlayImage {
                    Image(decorative: cg, scale: 1.0, orientation: .up)
                        .resizable()
                        .scaledToFit()
                        .opacity(0.55)
                        .ignoresSafeArea()
                }

                // 顶部信息条
                VStack(spacing: 4) {
                    HStack {
                        Button { dismiss() } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundColor(.white)
                                .padding(8)
                                .background(Color.black.opacity(0.5))
                                .clipShape(Circle())
                                .overlay(Circle().stroke(MonitorTheme.hairline, lineWidth: 1))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(stream.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            Text("\(stream.platform.label) · \(stream.codecLabel)")
                                .font(.system(size: 11))
                                .foregroundColor(.white.opacity(0.7))
                        }
                        Spacer()
                        Button { viewModel.togglePiP() } label: {
                            Label("画中画浮窗", systemImage: "pip.enter")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(viewModel.pip.isEnabled ? .black : .white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(viewModel.pip.isEnabled ? MonitorTheme.accent : Color.black.opacity(0.5))
                                .cornerRadius(8)
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(MonitorTheme.hairline, lineWidth: 1))
                        }
                        Button { viewModel.toggleVideoCallPiP() } label: {
                            Label("浮窗（新试验）", systemImage: "pip.enter")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(viewModel.videoCallPip.isEnabled ? .black : .white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(viewModel.videoCallPip.isEnabled ? MonitorTheme.accent : Color.black.opacity(0.5))
                                .cornerRadius(8)
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(MonitorTheme.hairline, lineWidth: 1))
                        }
                        if viewModel.isFrozen {
                            Text("已冻结")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.yellow)
                                .cornerRadius(6)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)

                    // 画中画开不了时的一句话原因（平时不显示）
                    if let pipError = viewModel.pip.errorMessage {
                        Text(pipError)
                            .font(.system(size: 11))
                            .foregroundColor(.red)
                            .padding(.horizontal, 12)
                    }
                    if let vcError = viewModel.videoCallPip.errorMessage {
                        Text(vcError)
                            .font(.system(size: 11))
                            .foregroundColor(.red)
                            .padding(.horizontal, 12)
                    }

                    // 曝光数字：高光溢出 / 死黑 / 平均亮度
                    if let scope = viewModel.grabber.scopeData {
                        HStack(spacing: 12) {
                            statChip(title: "高光溢出", value: String(format: "%.1f%%", scope.highlightClip * 100), warn: scope.highlightClip > 0.02)
                            statChip(title: "暗部死黑", value: String(format: "%.1f%%", scope.shadowClip * 100), warn: scope.shadowClip > 0.02)
                            statChip(title: "平均亮度", value: "\(Int(scope.meanLuma))", warn: false)
                        }
                        .padding(.horizontal, 12)
                    }

                    // 信号：分辨率 / 帧率 / 码率 / 丢帧 / 卡不卡（有数据才显示）
                    if viewModel.stats.stats.hasData {
                        HStack(spacing: 12) {
                            if let res = viewModel.stats.stats.resolutionText {
                                statChip(title: "分辨率", value: res, warn: false)
                            }
                            if let fps = viewModel.stats.stats.frameRateText {
                                statChip(title: "帧率", value: fps, warn: false)
                            }
                            if let bitrate = viewModel.stats.stats.bitrateText {
                                statChip(title: "码率", value: bitrate, warn: viewModel.stats.lowBitrateAdvice() != nil)
                            }
                            statChip(title: "丢帧", value: "\(viewModel.stats.stats.droppedFrames)", warn: viewModel.stats.stats.droppedFrames > 30)
                            statChip(title: "状态", value: viewModel.stats.stats.stalled ? "卡顿" : "流畅", warn: viewModel.stats.stats.stalled)
                        }
                        .padding(.horizontal, 12)
                    }
                }

                // 悬浮示波器面板
                ForEach($viewModel.panels) { $panel in
                    ScopePanelView(panel: $panel, data: viewModel.grabber.scopeData) {
                        viewModel.removePanel(id: $panel.wrappedValue.id)
                    }
                }

                // 智能建议面板
                if showAdvicePanel {
                    AdvicePanelView(
                        advice: advice,
                        hasData: viewModel.grabber.scopeData != nil,
                        panelWidth: min(340, geo.size.width - 16)
                    ) {
                        showAdvicePanel = false
                    }
                }

                // 底部工具栏
                VStack {
                    Spacer()
                    HStack(spacing: 10) {
                        toolButton(title: viewModel.isFrozen ? "继续" : "冻结帧", icon: viewModel.isFrozen ? "play.fill" : "snowflake") {
                            viewModel.isFrozen.toggle()
                        }
                        toolButton(title: "伪彩色", icon: "paintpalette.fill", active: viewModel.showFalseColor) {
                            viewModel.showFalseColor.toggle()
                        }
                        toolButton(title: "斑马纹", icon: "exclamationmark.triangle.fill", active: viewModel.showZebra) {
                            viewModel.showZebra.toggle()
                        }
                        toolButton(title: "达芬奇布局", icon: "rectangle.split.2x1") {
                            viewModel.applyDaVinciLayout(screenSize: geo.size)
                        }
                        Menu {
                            Button("波形图") { viewModel.addPanel(kind: .waveform, screenSize: geo.size) }
                            Button("矢量示波器") { viewModel.addPanel(kind: .vectorscope, screenSize: geo.size) }
                            Button("直方图") { viewModel.addPanel(kind: .histogram, screenSize: geo.size) }
                            Button("智能建议") { showAdvicePanel = true }
                        } label: {
                            Label("加面板", systemImage: "plus.circle.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color.white.opacity(0.10))
                                .cornerRadius(8)
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(MonitorTheme.hairline, lineWidth: 1))
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                }
            }
            .onAppear {
                if viewModel.panels.isEmpty {
                    viewModel.applyDaVinciLayout(screenSize: geo.size)
                }
            }
            .onDisappear {
                // 离开播放器：小窗关掉、合成撤掉，回到普通播放器
                viewModel.pip.disable()
                viewModel.videoCallPip.disable()
            }
            .onReceive(adviceTimer) { _ in
                // 约每秒按最新一帧刷新建议（画面进来之前不刷）
                if let scope = viewModel.grabber.scopeData {
                    var list = ScopeAdvisor.analyze(data: scope)
                    // 码率偏低（1080p 档 < 2Mbps）：全景容易糊，放最前面；
                    // “都正常”那条有问题在身就别留了，最多还是 3 条
                    if let bitrateAdvice = viewModel.stats.lowBitrateAdvice() {
                        if list.count == 1, list[0].level == .good {
                            list = []
                        }
                        list.insert(bitrateAdvice, at: 0)
                        list = Array(list.prefix(3))
                    }
                    advice = list
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)) { note in
                guard (note.object as? AVPlayerItem) == viewModel.player.currentItem else { return }
                playFailedMessage = "播不了，可能是地址过期了，返回重新解析一次"
            }
            .alert("播不了", isPresented: Binding(
                get: { playFailedMessage != nil },
                set: { if !$0 { playFailedMessage = nil } }
            )) {
                Button("返回") { dismiss() }
                Button("再试一次", role: .cancel) { playFailedMessage = nil }
            } message: {
                Text(playFailedMessage ?? "")
            }
            .alert("打不开", isPresented: Binding(
                get: { viewModel.loadError != nil },
                set: { if !$0 { viewModel.loadError = nil } }
            )) {
                Button("返回") { dismiss() }
            } message: {
                Text(viewModel.loadError ?? "")
            }
        }
        .navigationBarHidden(true)
    }

    private func statChip(title: String, value: String, warn: Bool) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.75))
            Text(value)
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(warn ? .red : .white)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.55))
        .cornerRadius(6)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(MonitorTheme.hairline, lineWidth: 1))
    }

    private func toolButton(title: String, icon: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(active ? .black : .white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(active ? MonitorTheme.accent : Color.white.opacity(0.10))
                .cornerRadius(8)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(MonitorTheme.hairline, lineWidth: 1))
        }
    }
}

// MARK: - 智能建议面板

/// 建议面板：和示波器面板同一个样子（标题栏拖动移动、点箭头收起、点叉关闭）。
/// 内容是 ScopeAdvisor 按最新一帧算出来的建议，最多 3 条，最严重的在最前面。
/// 建议只是建议，最后由用户自己判断。
struct AdvicePanelView: View {
    let advice: [ScopeAdvice]
    let hasData: Bool
    let panelWidth: CGFloat
    var onClose: () -> Void

    @State private var offset = CGSize(width: 8, height: 256)
    @State private var collapsed = false
    /// 拖动起点（translation 是从手势起点累计的，不能每次 onChanged 都累加）
    @State private var dragBase: CGSize?

    var body: some View {
        VStack(spacing: 0) {
            // 标题栏：拖动移动
            HStack(spacing: 6) {
                Image(systemName: "lightbulb.fill")
                    .font(.system(size: 11))
                    .foregroundColor(MonitorTheme.accent)
                Text("智能建议")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                Spacer()
                Button {
                    collapsed.toggle()
                } label: {
                    Image(systemName: collapsed ? "chevron.down" : "chevron.up")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white.opacity(0.8))
                }
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white.opacity(0.8))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(Color.black.opacity(0.55))
            .gesture(
                DragGesture()
                    .onChanged { value in
                        if dragBase == nil { dragBase = offset }
                        let base = dragBase ?? .zero
                        offset = CGSize(
                            width: base.width + value.translation.width,
                            height: base.height + value.translation.height
                        )
                    }
                    .onEnded { _ in dragBase = nil }
            )

            if !collapsed {
                VStack(alignment: .leading, spacing: 8) {
                    if !hasData {
                        Text("等画面进来…")
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.5))
                    } else {
                        ForEach(advice.indices, id: \.self) { i in
                            HStack(alignment: .top, spacing: 6) {
                                Circle()
                                    .fill(levelColor(advice[i].level))
                                    .frame(width: 8, height: 8)
                                    .padding(.top, 5)
                                Text(advice[i].text)
                                    .font(.system(size: 13))
                                    .foregroundColor(.white)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Text("只是建议，最后你自己定")
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(0.5))
                    }
                }
                .padding(10)
                .frame(width: panelWidth, alignment: .leading)
                .background(Color.black.opacity(0.72))
            }
        }
        .frame(width: panelWidth)
        .background(Color.black.opacity(0.35))
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(MonitorTheme.border, lineWidth: 1))
        .offset(offset)
    }

    private func levelColor(_ level: AdviceLevel) -> Color {
        switch level {
        case .severe: return .red
        case .notice: return .orange
        case .good: return MonitorTheme.accent
        }
    }
}
