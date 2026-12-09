import SwiftUI

/// 悬浮示波器：开着抖音/快手也能看示波器。
/// 做法：系统录屏抓整个手机屏幕 → 广播扩展算示波器 → 画中画小窗浮在任何 App 上面。
/// 注意：离开本页也不拆画中画控制器（FloatingScopesManager 是单例），
/// 小窗不会因为退回首页就消失；想停就点“收起小窗”或小窗上的 ×。
///
/// 界面（v2.1）：按专业广播监视器的感觉排——近黑底、收敛的暗绿点缀，
/// 预览面板是主角（没信号时也是淡淡的波形示意线，不是死黑空块），
/// 状态缩成一小排圆点加短词，两个动作是一对一样大的主次按钮，
/// 三段帮助文字收进“用法”。文案和行为一个字没动，只改样式和排布。
///
/// 抓屏按钮的重构（v1.9）：以前用透明的 RPSystemBroadcastPickerView 盖在绿条上，
/// 但选择器里真正能点的只是一个固定大小的小圆按钮，放大、盖层都扩不大可点区域，
/// 点绿条边上永远没反应。现在界面上是普通大按钮，点了去按选择器内部的按钮，
/// 系统列表照样弹出来；按不到就直接给一句提示，不会悄悄没反应。
struct FloatingScopesView: View {
    @ObservedObject private var manager = FloatingScopesManager.shared
    @ObservedObject private var snapshotStore = SnapshotStore.shared
    @StateObject private var pickerTrigger = BroadcastPickerTrigger()
    @State private var pickerMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                dashboardBlock
                previewBlock
                adviceBlock
                statusBlock
                actionsBlock
                modeBlock
                snapshotBlock
                usageBlock
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
        }
        .background(MonitorTheme.background)
        .preferredColorScheme(.dark)
        .navigationTitle("悬浮示波器")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            manager.prepareIfNeeded()
            // 进页就备好自动开小窗：抓屏一来、第一帧一到，小窗自己浮起来，不用再点一次
            manager.armAutoStart()
        }
    }

    // MARK: 实时读数仪表盘（v2.4 主界面，置顶）：数值 + 状态词 + 一行短提示

    private var dashboardBlock: some View {
        ReadingsDashboardView(metrics: manager.latestMetrics)
    }

    // MARK: 预览（主角）：画中画退回来的落点 + 最新一帧

    private var previewBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            MonitorTheme.sectionHeader("小窗画面")
            ZStack {
                // 画中画的源视图：小窗关掉时会落回这个位置，必须一直在界面里
                PiPSourceView(manager: manager)
                if let image = manager.previewImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                } else {
                    // 没信号也不是死黑空块：淡淡的波形示意线，像真监视器没信号的样子
                    NoSignalView(broadcasting: manager.isBroadcasting)
                }
            }
            .aspectRatio(4 / 3, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(MonitorTheme.border, lineWidth: 1)
            )
        }
    }

    // MARK: 建议句（不在图里，显示在预览图下方：正常文字，能换行、不截断。
    // 小窗（PiP）里只有示波器图本身，没有这句。）

    @ViewBuilder
    private var adviceBlock: some View {
        if let advice = manager.adviceText {
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .fill(adviceDotColor)
                    .frame(width: 7, height: 7)
                    .padding(.top, 5)
                Text(advice)
                    .font(.system(size: 13))
                    .foregroundColor(MonitorTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .background(MonitorTheme.panel)
            .cornerRadius(12)
        }
    }

    /// 建议句圆点的颜色：严重红、注意琥珀、良好绿
    private var adviceDotColor: Color {
        switch manager.adviceLevel {
        case "severe": return .red
        case "notice": return MonitorTheme.amber
        case "good": return MonitorTheme.accentSoft
        default: return Color.white.opacity(0.35)
        }
    }

    // MARK: 状态（一小排圆点加短词，时间数字用等宽字体）

    private var statusBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            MonitorTheme.sectionHeader("状态")
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    statusDot
                    Text(manager.status.text)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(MonitorTheme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer()
                    if let lastFrameAt = manager.lastFrameAt {
                        Text("上次收到画面")
                            .font(.system(size: 12))
                            .foregroundColor(MonitorTheme.textSecondary)
                        Text(lastFrameAt, style: .relative)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(MonitorTheme.textSecondary)
                    }
                }
                HStack(spacing: 8) {
                    Circle()
                        .fill(channelDotColor)
                        .frame(width: 7, height: 7)
                    Text("画面通道")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(MonitorTheme.textPrimary)
                    Text(manager.channelText)
                        .font(.system(size: 13))
                        .foregroundColor(channelValueColor)
                }
                // 扩展活着但还没出画面、且知道失败原因时，把原因露出来，
                // 真机上一次就能定位，不用再猜。
                if manager.channel == .loopback,
                   manager.loopbackState == .connecting,
                   !manager.loopbackLastError.isEmpty {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(MonitorTheme.amber)
                            .frame(width: 7, height: 7)
                        Text("扩展诊断")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(MonitorTheme.textPrimary)
                        Text(manager.loopbackLastError)
                            .font(.system(size: 13))
                            .foregroundColor(MonitorTheme.amber)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
            }
            .padding(12)
            .background(MonitorTheme.panel)
            .cornerRadius(12)
        }
    }

    /// 状态圆点：抓屏中/小窗已浮是绿，出错是红，等第一帧是琥珀，其他是灰
    private var statusDot: some View {
        let color: Color
        switch manager.status {
        case .broadcasting, .pipActive:
            color = MonitorTheme.accentSoft
        case .waitingFirstFrame:
            color = MonitorTheme.amber
        case .error:
            color = .red
        default:
            color = Color.white.opacity(0.35)
        }
        return Circle()
            .fill(color)
            .frame(width: 7, height: 7)
    }

    /// 画面通道圆点的颜色：绿 = 正常在走，琥珀 = 已连接等帧，红 = 扩展没响应，灰 = 还没开始
    private var channelDotColor: Color {
        switch manager.channelTone {
        case .green: return MonitorTheme.accentSoft
        case .amber: return MonitorTheme.amber
        case .red: return .red
        case .grey: return Color.white.opacity(0.35)
        }
    }

    /// 画面通道文案的颜色：和圆点同色（还没开始时是灰字）
    private var channelValueColor: Color {
        switch manager.channelTone {
        case .green: return MonitorTheme.accentSoft
        case .amber: return MonitorTheme.amber
        case .red: return .red
        case .grey: return MonitorTheme.textSecondary
        }
    }

    // MARK: 动作（一对一样大的主次按钮）

    private var actionsBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                // 主按钮：大绿按钮是普通按钮，整块都能点；点了去按藏起来的系统选择器内部按钮。
                Button {
                    // 记一笔“用户点了抓屏”：本机通道下靠它判断“扩展没响应”
                    manager.noteCaptureRequested()
                    if pickerTrigger.present() {
                        pickerMessage = "已打开选择器，选“直播示波器”开始抓屏"
                    } else {
                        pickerMessage = "没弹出来？去控制中心长按录屏，选“直播示波器”"
                    }
                } label: {
                    Text("点这里开始抓屏")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(MonitorTheme.accentDeep)
                        .cornerRadius(12)
                }
                .buttonStyle(.plain)

                // 次按钮：和主按钮一样大，描边；小窗已浮起来时变成“收起小窗”
                if manager.status == .pipActive {
                    Button {
                        manager.stopFloating()
                    } label: {
                        Text("收起小窗")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.red)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(MonitorTheme.border, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        manager.startFloating()
                    } label: {
                        Text("开始悬浮小窗")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(MonitorTheme.textPrimary)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(MonitorTheme.border, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            // 藏起来的系统选择器：1×1，不占地方、不接点击，只提供内部按钮给上面按
            HiddenBroadcastPicker(trigger: pickerTrigger)
                .frame(width: 1, height: 1)
                .clipped()

            if let pickerMessage {
                Text(pickerMessage)
                    .font(.footnote)
                    .foregroundColor(MonitorTheme.textSecondary)
            }
        }
    }

    // MARK: 小窗里显示什么（v2.4：只剩三档，读数默认；矢量/直方图是佐证，想看再点）

    private var modeBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            MonitorTheme.sectionHeader("小窗里显示什么")
            Picker("显示", selection: $manager.scopeKind) {
                ForEach(FloatingScopeKind.allCases, id: \.self) { kind in
                    Text(kind.label).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .padding(12)
            .background(MonitorTheme.panel)
            .cornerRadius(12)
        }
    }

    // MARK: 存一张（调前调后对比）：存当前画面 + 当时那组读数，最多留两张

    private var snapshotBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            MonitorTheme.sectionHeader("调前调后对比")
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    if let image = manager.previewImage, let metrics = manager.latestMetrics {
                        snapshotStore.save(image: image, metrics: metrics)
                    }
                } label: {
                    Text(snapshotButtonLabel)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(MonitorTheme.textPrimary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(MonitorTheme.border, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .disabled(manager.previewImage == nil || manager.latestMetrics == nil)
                if snapshotStore.snapshots.count == 2 {
                    SnapshotCompareView(
                        before: snapshotStore.snapshots[0],
                        after: snapshotStore.snapshots[1],
                        store: snapshotStore
                    )
                } else if let first = snapshotStore.snapshots.first {
                    SnapshotSingleView(snapshot: first, store: snapshotStore)
                }
                if !snapshotStore.snapshots.isEmpty {
                    Button("清除已存的画面") {
                        snapshotStore.clear()
                    }
                    .font(.system(size: 13))
                    .foregroundColor(.red)
                }
            }
            .padding(12)
            .background(MonitorTheme.panel)
            .cornerRadius(12)
        }
    }

    private var snapshotButtonLabel: String {
        switch snapshotStore.snapshots.count {
        case 0: return "存一张（调前）"
        case 1: return "再存一张（调后）"
        default: return "存一张（替换最早那张）"
        }
    }

    // MARK: 用法（三段帮助文字，小字体收在一起）

    private var usageBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            MonitorTheme.sectionHeader("用法")
            VStack(alignment: .leading, spacing: 6) {
                Text("也可以直接去控制中心长按录屏，选“直播示波器”。")
                Text("装在容器里不显示：要 SideStore 直接装，装完重启一次手机，再去控制中心看。")
                Text("停录屏：点顶部红条 → 停止。")
            }
            .font(.system(size: 12))
            .foregroundColor(MonitorTheme.textSecondary)
            .padding(12)
            .background(MonitorTheme.panel)
            .cornerRadius(12)
        }
    }
}

// MARK: - 没信号占位：淡淡的波形示意线

/// 没信号时也别留死黑空块：两条淡网格线 + 一条淡波形示意线 + 原来的提示文字，
/// 像真监视器没信号的样子。
struct NoSignalView: View {
    let broadcasting: Bool

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                Spacer()
                Rectangle()
                    .fill(Color.white.opacity(0.05))
                    .frame(height: 1)
                Spacer()
                Rectangle()
                    .fill(Color.white.opacity(0.05))
                    .frame(height: 1)
                Spacer()
            }
            NoSignalWaveform()
                .stroke(Color.white.opacity(0.12), lineWidth: 1.5)
            Text(broadcasting ? "抓屏中，等第一帧画面…" : "还没开始抓屏")
                .font(.subheadline)
                .foregroundColor(MonitorTheme.textSecondary)
        }
    }
}

/// 一条淡淡的正弦示意线。
struct NoSignalWaveform: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let midY = rect.height * 0.5
        let amplitude = rect.height * 0.18
        for x in stride(from: CGFloat(0), through: rect.width, by: 2) {
            let y = midY + sin(x / rect.width * .pi * 3) * amplitude
            if x == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        return path
    }
}

// MARK: - 画中画源视图

/// 画中画退回来的落点，必须一直在界面里（FloatingScopesManager.ensureSourceView 只建一次）。
struct PiPSourceView: UIViewRepresentable {
    let manager: FloatingScopesManager

    func makeUIView(context: Context) -> UIView {
        manager.ensureSourceView()
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
