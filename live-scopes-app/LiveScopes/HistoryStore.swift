import Foundation

/// 历史记录（只存输入文本、标题、平台、时间，不存流地址——地址会过期）。
final class HistoryStore: ObservableObject {
    @Published private(set) var items: [HistoryItem] = []

    private let key = "livescopes-history"
    private let maxCount = 20

    init() { load() }

    func add(input: String, title: String, platform: LivePlatform) {
        let item = HistoryItem(input: input, title: title, platform: platform, date: Date())
        items.removeAll { $0.input == input }
        items.insert(item, at: 0)
        items = Array(items.prefix(maxCount))
        save()
    }

    func remove(_ item: HistoryItem) {
        items.removeAll { $0.input == item.input }
        save()
    }

    func clear() {
        items = []
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([HistoryItem].self, from: data) else { return }
        items = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
