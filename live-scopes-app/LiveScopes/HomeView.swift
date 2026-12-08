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

    // MARK: 输入

    private var inputSection: some View {
        Section(header: Text("直播间链接或播放地址")) {
            TextField("粘贴抖音 / 快手直播间链接，或 .m3u8 / .mp4 地址", text: $viewModel.input, axis: .vertical)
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
            Text("抖音自动解析原画流；快手解析不了就直接粘 .m3u8 地址。")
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
}
