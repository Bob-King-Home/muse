import ReplayKit
import SwiftUI

/// 悬浮示波器（实验）：开着抖音/快手也能看示波器。
/// 做法：系统录屏抓整个手机屏幕 → 广播扩展算示波器 → 画中画小窗浮在任何 App 上面。
/// 注意：离开本页也不拆画中画控制器（FloatingScopesManager 是单例），
/// 小窗不会因为退回首页就消失；想停就点“收起小窗”或小窗上的 ×。
struct FloatingScopesView: View {
    @ObservedObject private var manager = FloatingScopesManager.shared

    var body: some View {
        List {
            introSection
            kindSection
            broadcastSection
            previewSection
            stepsSection
            limitsSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("悬浮示波器")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            manager.prepareIfNeeded()
        }
    }

    // MARK: 说明

    private var introSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("开着抖音也能看示波器。")
                    .font(.headline)
                Text("点下面的录屏按钮开始抓屏，扩展会算当前屏幕画面的示波器，再用画中画小窗浮在任何 App 上面。")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
            .listRowSeparator(.hidden)
        }
    }

    // MARK: 小窗里显示什么（进画中画之前选好）

    private var kindSection: some View {
        Section(header: Text("小窗里显示什么")) {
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
            Text("默认是波形+矢量+溢出数字的组合图；种类在进小窗之前选好，进小窗之后改了要重新开小窗才生效。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    // MARK: 录屏 + 状态 + 开小窗

    private var broadcastSection: some View {
        Section(header: Text("抓屏")) {
            HStack {
                Text("开始抓屏")
                Spacer()
                BroadcastPickerButton()
                    .frame(width: 60, height: 44)
            }
            Text("点右边的录屏按钮，在弹出的列表里选“直播示波器”，就开始抓整个手机屏幕。")
                .font(.footnote)
                .foregroundColor(.secondary)

            HStack {
                Text("状态")
                Spacer()
                Text(manager.status.text)
                    .foregroundColor(manager.status == .pipActive ? .green : .primary)
            }
            if let lastFrameAt = manager.lastFrameAt {
                HStack {
                    Text("上次收到画面")
                    Spacer()
                    Text(lastFrameAt, style: .relative)
                        .foregroundColor(.secondary)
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
                .buttonStyle(.borderedProminent)
                // 故意不禁用：还没录屏也可以先点，开始录屏后小窗会自动浮起来
            }
            Text("停止抓屏：点屏幕顶部的红色条（或灵动岛）→ 停止。App 里停不掉录屏，这是系统规定的。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    // MARK: 预览（画中画退回来的落点 + 最新一帧）

    private var previewSection: some View {
        Section(header: Text("小窗预览")) {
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
                        .foregroundColor(.secondary)
                }
            }
            .frame(height: 200)
            .frame(maxWidth: .infinity)
            .background(Color.black)
            .cornerRadius(8)
        }
    }

    // MARK: 怎么用

    private var stepsSection: some View {
        Section(header: Text("怎么用")) {
            VStack(alignment: .leading, spacing: 8) {
                Text("1. 上面选好小窗里显示哪种示波器（默认组合图）。")
                Text("2. 点“开始抓屏”右边的录屏按钮，选“直播示波器”。")
                Text("3. 状态变成“抓屏中”后，点“开始悬浮小窗”。")
                Text("4. 切到抖音、快手或者桌面，小窗就浮在上面了；小窗可以拖到屏幕四角。")
                Text("5. 不想看了：点小窗上的 × 收起，再点顶部红条停录屏。")
            }
            .font(.system(size: 14))
        }
    }

    // MARK: 限制

    private var limitsSection: some View {
        Section(header: Text("先说清楚（实验功能）")) {
            VStack(alignment: .leading, spacing: 8) {
                Label("小窗画面每秒约 5 帧，延迟大概零点几秒，看曝光色彩够用，别当逐帧对表用。", systemImage: "info.circle")
                Label("录屏要一直开着，比平时费电；录屏时手机顶部会一直显示红色条。", systemImage: "info.circle")
                Label("抓的是整个屏幕：抖音快手的画面能抓；有版权保护的视频 App 会抓到黑屏，这是系统限制。", systemImage: "info.circle")
                Label("免费证书下 App Groups 能不能用还没验证过——如果一直没画面、状态卡在“等抓屏”，很可能就是 App Groups 没过，播放器模式不受影响。", systemImage: "info.circle")
            }
            .font(.system(size: 13))
            .foregroundColor(.secondary)
        }
    }
}

// MARK: - 系统录屏选择器按钮

/// RPSystemBroadcastPickerView：点一下弹出系统列表，选我们的广播扩展就开始抓屏。
/// preferredExtension 直接选中“直播示波器”，用户不用在列表里找。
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
