import ReplayKit
import SwiftUI

/// 悬浮示波器（实验）：开着抖音/快手也能看示波器。
/// 做法：系统录屏抓整个手机屏幕 → 广播扩展算示波器 → 画中画小窗浮在任何 App 上面。
/// 注意：离开本页也不拆画中画控制器（FloatingScopesManager 是单例），
/// 小窗不会因为退回首页就消失；想停就点“收起小窗”或小窗上的 ×。
struct FloatingScopesView: View {
    @ObservedObject private var manager = FloatingScopesManager.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if EnvironmentDetector.isRunningInLiveContainer {
            // 容器里浮窗抓屏走不通（扩展注册不上）：不放点了没反应的录屏按钮，
            // 只给一句话说明 + 回首页播流的按钮。
            liveContainerFallback
                .preferredColorScheme(.dark)
                .navigationTitle("悬浮示波器")
                .navigationBarTitleDisplayMode(.inline)
        } else {
            List {
                kindSection
                broadcastSection
                previewSection
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(MonitorTheme.background)
            .listRowSeparatorTint(MonitorTheme.hairline)
            .preferredColorScheme(.dark)
            .navigationTitle("悬浮示波器")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                manager.prepareIfNeeded()
                // 进页就备好自动开小窗：抓屏一来、第一帧一到，小窗自己浮起来，不用再点一次
                manager.armAutoStart()
            }
        }
    }

    // MARK: LiveContainer 兜底（浮窗不可用）

    private var liveContainerFallback: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("LiveContainer 里装的 App 注册不上系统录屏扩展，浮窗抓屏用不了。")
                .font(.system(size: 15))
                .foregroundColor(MonitorTheme.textPrimary)
            Button("去播放器模式") {
                dismiss()
            }
            .buttonStyle(.plain)
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(.black)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(MonitorTheme.accent)
            .cornerRadius(9)
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MonitorTheme.background)
    }

    // MARK: 小窗里显示什么（进画中画之前选好）

    private var kindSection: some View {
        Section(header: MonitorTheme.sectionHeader("小窗里显示什么")) {
            Picker("示波器", selection: $manager.scopeKind) {
                ForEach(FloatingScopeKind.allCases, id: \.self) { kind in
                    Text(kind.label).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            Picker("波形", selection: $manager.waveformMode) {
                ForEach(FloatingWaveformMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
        }
        .listRowBackground(MonitorTheme.background)
    }

    // MARK: 录屏 + 状态 + 开小窗

    private var broadcastSection: some View {
        Section(header: MonitorTheme.sectionHeader("抓屏")) {
            // 大录屏按钮：整个按钮区域就是系统录屏选择器，点哪里都弹出系统列表。
            // 下面那层是按钮的样子，上面盖一层几乎透明的 RPSystemBroadcastPickerView 接手点击；
            // 文字不拦截点击（allowsHitTesting(false)），点的是选择器本身。
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(MonitorTheme.accent)
                Text("点这里开始抓屏")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.black)
                    .allowsHitTesting(false)
                BroadcastPickerButton()
                    .opacity(0.02)
            }
            .frame(maxWidth: .infinity, minHeight: 56)

            HStack {
                Text("状态")
                    .foregroundColor(MonitorTheme.textPrimary)
                Spacer()
                Text(manager.status.text)
                    .foregroundColor(manager.status == .pipActive ? MonitorTheme.accent : MonitorTheme.textPrimary)
            }
            if let lastFrameAt = manager.lastFrameAt {
                HStack {
                    Text("上次收到画面")
                        .foregroundColor(MonitorTheme.textPrimary)
                    Spacer()
                    Text(lastFrameAt, style: .relative)
                        .foregroundColor(MonitorTheme.textSecondary)
                }
            }

            if manager.status == .pipActive {
                Button("收起小窗", role: .destructive) {
                    manager.stopFloating()
                }
            } else {
                Button("开始悬浮小窗") {
                    manager.startFloating()
                }
                .buttonStyle(.plain)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(MonitorTheme.textPrimary)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(MonitorTheme.panel)
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(MonitorTheme.border, lineWidth: 1))
                // 没抓屏时也能点，点了只给一句短提示（状态栏会显示“先点上面大按钮开始抓屏”）
            }
            Text("列表里没有“直播示波器”：去控制中心长按录屏按钮选它。")
                .font(.footnote)
                .foregroundColor(MonitorTheme.textSecondary)
            Text("停录屏：点顶部红条 → 停止。")
                .font(.footnote)
                .foregroundColor(MonitorTheme.textSecondary)
        }
        .listRowBackground(MonitorTheme.background)
    }

    // MARK: 预览（画中画退回来的落点 + 最新一帧）

    private var previewSection: some View {
        Section(header: MonitorTheme.sectionHeader("小窗预览")) {
            ZStack {
                // 画中画的源视图：小窗关掉时会落回这个位置，必须一直在界面里
                PiPSourceView(manager: manager)
                if let image = manager.previewImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                } else {
                    Text(manager.isBroadcasting ? "抓屏中，等第一帧画面…" : "还没开始抓屏")
                        .font(.subheadline)
                        .foregroundColor(MonitorTheme.textSecondary)
                }
            }
            .frame(height: 200)
            .frame(maxWidth: .infinity)
            .background(Color.black)
            .cornerRadius(8)
        }
        .listRowBackground(MonitorTheme.background)
    }
}

// MARK: - 系统录屏选择器按钮

/// RPSystemBroadcastPickerView：点一下弹出系统列表，选我们的广播扩展就开始抓屏。
/// preferredExtension 直接选中“直播示波器”，用户不用在列表里找。
/// 注意：这个视图自己带一个占满整个 bounds 的系统按钮，所以外层给它多大，
/// 可点区域就有多大；别再把它缩成 60×44 的小框。
struct BroadcastPickerButton: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView()
        picker.preferredExtension = BroadcastShared.broadcastExtensionBundleID
        picker.showsMicrophoneButton = false
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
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
