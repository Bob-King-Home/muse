import SwiftUI

/// 悬浮示波器：开着抖音/快手也能看示波器。
/// 做法：系统录屏抓整个手机屏幕 → 广播扩展算示波器 → 画中画小窗浮在任何 App 上面。
/// 注意：离开本页也不拆画中画控制器（FloatingScopesManager 是单例），
/// 小窗不会因为退回首页就消失；想停就点“收起小窗”或小窗上的 ×。
///
/// 抓屏按钮的重构（v1.9）：以前用透明的 RPSystemBroadcastPickerView 盖在绿条上，
/// 但选择器里真正能点的只是一个固定大小的小圆按钮，放大、盖层都扩不大可点区域，
/// 点绿条边上永远没反应。现在界面上是普通大按钮，点了去按选择器内部的按钮，
/// 系统列表照样弹出来；按不到就直接给一句提示，不会悄悄没反应。
struct FloatingScopesView: View {
    @ObservedObject private var manager = FloatingScopesManager.shared
    @StateObject private var pickerTrigger = BroadcastPickerTrigger()
    @State private var pickerMessage: String?

    var body: some View {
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

    // MARK: 抓屏 + 状态 + 开小窗

    private var broadcastSection: some View {
        Section(header: MonitorTheme.sectionHeader("抓屏")) {
            // 大绿按钮是普通按钮，整条都能点；点了去按藏起来的系统选择器内部按钮。
            Button {
                if pickerTrigger.present() {
                    pickerMessage = "已打开选择器，选“直播示波器”开始抓屏"
                } else {
                    pickerMessage = "没弹出来？去控制中心长按录屏，选“直播示波器”"
                }
            } label: {
                Text("点这里开始抓屏")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.black)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(MonitorTheme.accent)
                    .cornerRadius(12)
            }
            .buttonStyle(.plain)
            // 藏起来的系统选择器：1×1，不占地方、不接点击，只提供内部按钮给上面按
            HiddenBroadcastPicker(trigger: pickerTrigger)
                .frame(width: 1, height: 1)
                .clipped()

            if let pickerMessage {
                Text(pickerMessage)
                    .font(.footnote)
                    .foregroundColor(MonitorTheme.textSecondary)
            }

            HStack {
                Text("状态")
                    .foregroundColor(MonitorTheme.textPrimary)
                Spacer()
                Text(manager.status.text)
                    .foregroundColor(manager.status == .pipActive ? MonitorTheme.accent : MonitorTheme.textPrimary)
            }
            HStack {
                Text("共享容器")
                    .foregroundColor(MonitorTheme.textPrimary)
                Spacer()
                Text(BroadcastShared.sharedContainerURL() == nil ? "打不开，小窗会没画面" : "正常")
                    .foregroundColor(BroadcastShared.sharedContainerURL() == nil ? .orange : MonitorTheme.textSecondary)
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
            Text("也可以直接去控制中心长按录屏，选“直播示波器”。")
                .font(.footnote)
                .foregroundColor(MonitorTheme.textSecondary)
            Text("装在容器里不显示：要 SideStore 直接装，装完重启一次手机，再去控制中心看。")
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

// MARK: - 画中画源视图

/// 画中画退回来的落点，必须一直在界面里（FloatingScopesManager.ensureSourceView 只建一次）。
struct PiPSourceView: UIViewRepresentable {
    let manager: FloatingScopesManager

    func makeUIView(context: Context) -> UIView {
        manager.ensureSourceView()
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
