import AVFoundation
import Combine
import SwiftUI

/// 播放器 ViewModel：管 AVPlayer、取帧、面板状态。
final class PlayerViewModel: ObservableObject {
    let stream: ResolvedStream
    let player: AVPlayer
    let grabber = FrameGrabber()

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
        if let url = URL(string: stream.url) {
            let item = AVPlayerItem(url: url)
            player.replaceCurrentItem(with: item)
            grabber.start(player: player, item: item)
            player.play()
        } else {
            loadError = "这个播放地址打不开"
        }
    }

    deinit {
        player.pause()
        grabber.stop()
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

    init(stream: ResolvedStream) {
        self.stream = stream
        _viewModel = StateObject(wrappedValue: PlayerViewModel(stream: stream))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()

                // 直播画面
                PlayerView(player: viewModel.player)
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

                    // 曝光数字：高光溢出 / 死黑 / 平均亮度
                    if let scope = viewModel.grabber.scopeData {
                        HStack(spacing: 12) {
                            statChip(title: "高光溢出", value: String(format: "%.1f%%", scope.highlightClip * 100), warn: scope.highlightClip > 0.02)
                            statChip(title: "暗部死黑", value: String(format: "%.1f%%", scope.shadowClip * 100), warn: scope.shadowClip > 0.02)
                            statChip(title: "平均亮度", value: "\(Int(scope.meanLuma))", warn: false)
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
                        } label: {
                            Label("加面板", systemImage: "plus.circle.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color.white.opacity(0.2))
                                .cornerRadius(8)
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
    }

    private func toolButton(title: String, icon: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(active ? .black : .white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(active ? Color(red: 0, green: 0.9, blue: 0.63) : Color.white.opacity(0.2))
                .cornerRadius(8)
        }
    }
}
