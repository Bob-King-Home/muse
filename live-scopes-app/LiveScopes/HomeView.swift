import Combine
import SwiftUI
import UIKit

/// 首页 ViewModel：输入链接 → 解析 → 交给播放器。
final class HomeViewModel: ObservableObject {
    @Published var input = ""
    @Published var isResolving = false
    @Published var errorMessage: String?
    @Published var activeStream: ResolvedStream?
    @Published var showPlayer = false

    let history = HistoryStore()
    private var cancellables = Set<AnyCancellable>()

    init() {
        // HistoryStore 是嵌套的 ObservableObject，它的 @Published 变化要转发出来界面才会刷新
        history.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    func pasteFromClipboard() {
        if let text = UIPasteboard.general.string {
            input = text
        }
    }

    func resolveAndPlay() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            errorMessage = "先粘贴一个直播间链接或播放地址"
            return
        }
        isResolving = true
        errorMessage = nil
        StreamResolver.resolve(input: text) { [weak self] result in
            guard let self else { return }
            self.isResolving = false
            switch result {
            case .failure(let error):
                self.errorMessage = error.localizedDescription
            case .success(let stream):
                self.history.add(input: text, title: stream.title, platform: stream.platform)
                self.activeStream = stream
                self.showPlayer = true
            }
        }
    }

    func playHistory(_ item: HistoryItem) {
        input = item.input
        resolveAndPlay()
    }
}

// MARK: - 首页

struct HomeView: View {
    @StateObject private var viewModel = HomeViewModel()

    var body: some View {
        NavigationStack {
            List {
                headerSection
                inputSection
                floatingSection
                if let error = viewModel.errorMessage {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 14))
                            .foregroundColor(.orange)
                    }
                }
                historySection
                tipsSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("直播示波器")
            .navigationBarTitleDisplayMode(.large)
            // 用 Bool 驱动跳转：返回后再次解析同一个直播间也能重新进播放页
            .navigationDestination(isPresented: $viewModel.showPlayer) {
                if let stream = viewModel.activeStream {
                    PlayerScreen(stream: stream)
                }
            }
        }
    }

    // MARK: 顶部说明

    private var headerSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("边看直播，边看示波器。")
                    .font(.headline)
                Text("波形图看曝光，矢量示波器看色彩偏不偏，直方图看亮暗分布——和达芬奇调色里那套是一个画法。")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
            .listRowSeparator(.hidden)
        }
    }

    // MARK: 输入

    private var inputSection: some View {
        Section(header: Text("直播间链接或播放地址")) {
            TextField("粘贴抖音 / 快手直播间链接，或 .m3u8 地址", text: $viewModel.input, axis: .vertical)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .lineLimit(3)
            HStack {
                Button("从剪贴板粘贴") {
                    viewModel.pasteFromClipboard()
                }
                .buttonStyle(.bordered)
                Spacer()
                Button {
                    viewModel.resolveAndPlay()
                } label: {
                    if viewModel.isResolving {
                        ProgressView()
                    } else {
                        Text("解析并播放")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isResolving)
            }
            Text("抖音链接自动解析原画流（优先 H.264）；快手链接尽力解析，解析不了就直接粘贴 .m3u8 地址。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    // MARK: 悬浮示波器（实验）

    private var floatingSection: some View {
        Section(header: Text("悬浮示波器（实验）")) {
            NavigationLink {
                FloatingScopesView()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("悬浮示波器")
                        .font(.system(size: 14))
                    Text("开着抖音也能看：抓屏算示波器，小窗浮在任何 App 上面。")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
            Text("实验功能：用系统录屏抓画面，画中画小窗显示。延迟和稳定性待真机验证。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    // MARK: 历史

    private var historySection: some View {
        Section(header: Text("最近看过")) {
            if viewModel.history.items.isEmpty {
                Text("还没有记录，解析过的直播间会出现在这里。")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                ForEach(viewModel.history.items) { item in
                    Button {
                        viewModel.playHistory(item)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title.isEmpty ? item.input : item.title)
                                .font(.system(size: 14))
                                .lineLimit(1)
                            Text("\(item.platform.label) · \(item.date, style: .relative)前")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                        }
                    }
                    .swipeActions {
                        Button("删除", role: .destructive) {
                            viewModel.history.remove(item)
                        }
                    }
                }
                Button("清空记录", role: .destructive) {
                    viewModel.history.clear()
                }
            }
        }
    }

    // MARK: 注意事项

    private var tipsSection: some View {
        Section(header: Text("先说清楚")) {
            Label("iOS 不让一个 App 在别的 App 上画悬浮窗，所以是本 App 自己播流、自己算示波器。", systemImage: "info.circle")
            Label("示波器读的是平台压缩后的画面，判断曝光色彩够用，但不是摄像机原始信号，别当调色监看的绝对标准。", systemImage: "info.circle")
            Label("抖音的播放地址会过期，播着播着断了就返回重新解析一次。", systemImage: "info.circle")
            Label("快手解析是实验功能，按公开的页面结构实现，还没拿真实直播间跑通过；失败时直接粘贴 .m3u8 地址最稳。", systemImage: "info.circle")
        }
        .font(.system(size: 13))
        .foregroundColor(.secondary)
    }
}
