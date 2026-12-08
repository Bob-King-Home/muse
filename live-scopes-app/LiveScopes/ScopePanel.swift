import SwiftUI

/// 悬浮面板里的示波器种类。点面板标题可以循环切换。
enum ScopeKind: String, CaseIterable {
    case waveform
    case vectorscope
    case histogram

    var label: String {
        switch self {
        case .waveform: return "波形图"
        case .vectorscope: return "矢量示波器"
        case .histogram: return "直方图"
        }
    }

    func next() -> ScopeKind {
        switch self {
        case .waveform: return .vectorscope
        case .vectorscope: return .histogram
        case .histogram: return .waveform
        }
    }
}

/// 一块悬浮面板的状态：位置、大小、种类、是否收起。
struct PanelState: Identifiable, Equatable {
    let id = UUID()
    var kind: ScopeKind
    var offset: CGSize
    var size: CGSize
    var collapsed: Bool = false
}

/// 可拖动、可缩放、可收起的悬浮面板。
/// 标题栏拖动移动；右下角小把手拖动改大小；点标题切换示波器种类。
struct ScopePanelView: View {
    @Binding var panel: PanelState
    let data: ScopeData?
    var onClose: () -> Void

    @State private var waveMode: WaveformMode = .luma
    @State private var histMode: HistogramMode = .luma
    /// 拖动起点（translation 是从手势起点累计的，不能每次 onChanged 都累加）
    @State private var dragBase: CGSize?
    @State private var resizeBase: CGSize?

    var body: some View {
        VStack(spacing: 0) {
            // 标题栏：拖动移动
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.6))
                Text(panel.kind.label)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .onTapGesture { panel.kind = panel.kind.next() }
                Spacer()
                if panel.kind == .waveform {
                    Picker("", selection: $waveMode) {
                        Text("亮度").tag(WaveformMode.luma)
                        Text("RGB").tag(WaveformMode.parade)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 96)
                }
                if panel.kind == .histogram {
                    Picker("", selection: $histMode) {
                        Text("亮度").tag(HistogramMode.luma)
                        Text("RGB").tag(HistogramMode.rgb)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 96)
                }
                Button {
                    panel.collapsed.toggle()
                } label: {
                    Image(systemName: panel.collapsed ? "chevron.down" : "chevron.up")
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
                        if dragBase == nil { dragBase = panel.offset }
                        let base = dragBase ?? .zero
                        panel.offset = CGSize(
                            width: base.width + value.translation.width,
                            height: base.height + value.translation.height
                        )
                    }
                    .onEnded { _ in dragBase = nil }
            )

            if !panel.collapsed {
                ZStack {
                    Color.black.opacity(0.72)
                    switch panel.kind {
                    case .waveform:
                        WaveformView(data: data, mode: waveMode)
                            .padding(6)
                    case .vectorscope:
                        VectorscopeView(data: data)
                            .padding(6)
                    case .histogram:
                        HistogramView(data: data, mode: histMode)
                            .padding(6)
                    }
                    if data == nil {
                        Text("等画面进来…")
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.5))
                    }
                    // 右下角缩放把手
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                                .font(.system(size: 11))
                                .foregroundColor(.white.opacity(0.6))
                                .padding(6)
                                .contentShape(Rectangle())
                                .gesture(
                                    DragGesture()
                                        .onChanged { value in
                                            if resizeBase == nil { resizeBase = panel.size }
                                            let base = resizeBase ?? panel.size
                                            panel.size.width = max(150, min(700, base.width + value.translation.width))
                                            panel.size.height = max(120, min(600, base.height + value.translation.height))
                                        }
                                        .onEnded { _ in resizeBase = nil }
                                )
                        }
                    }
                }
                .frame(height: panel.size.height - 34)
            }
        }
        .frame(width: panel.size.width, height: panel.collapsed ? 34 : panel.size.height)
        .background(Color.black.opacity(0.35))
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.25), lineWidth: 1))
        .offset(panel.offset)
    }
}
