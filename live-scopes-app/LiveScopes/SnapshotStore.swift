import Foundation
import UIKit
import SwiftUI

/// “存一张”：存当前画面（小窗那张 720×540 图）+ 当时那组读数，存在 App 本地。
/// 最多留两张：第一张是调前，第二张是调后，并排对比读数变化。
/// 不联网、不进相册，只存在 App 自己的 Documents 里。
struct SavedSnapshot: Identifiable, Codable {
    let id: UUID
    let date: Date
    let imageFileName: String
    let metrics: FrameMetrics
}

final class SnapshotStore: ObservableObject {
    static let shared = SnapshotStore()

    @Published private(set) var snapshots: [SavedSnapshot] = []

    private let directory: URL
    private let indexFile: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        directory = docs.appendingPathComponent("snapshots", isDirectory: true)
        indexFile = directory.appendingPathComponent("index.json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        load()
    }

    func save(image: UIImage, metrics: FrameMetrics) {
        guard let jpeg = image.jpegData(compressionQuality: 0.85) else { return }
        let id = UUID()
        let fileName = "\(id.uuidString).jpg"
        do {
            try jpeg.write(to: directory.appendingPathComponent(fileName), options: [.atomic])
        } catch {
            return
        }
        var list = snapshots
        list.append(SavedSnapshot(id: id, date: Date(), imageFileName: fileName, metrics: metrics))
        // 最多两张：超了就把最早那张连图带记录一起删掉
        while list.count > 2 {
            let old = list.removeFirst()
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(old.imageFileName))
        }
        snapshots = list
        persist()
    }

    func clear() {
        for s in snapshots {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(s.imageFileName))
        }
        snapshots = []
        persist()
    }

    func image(for snapshot: SavedSnapshot) -> UIImage? {
        UIImage(contentsOfFile: directory.appendingPathComponent(snapshot.imageFileName).path)
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexFile),
              let list = try? JSONDecoder().decode([SavedSnapshot].self, from: data) else { return }
        // 只留图还在的记录（图被系统清了就别留空记录）
        snapshots = list.filter {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.imageFileName).path)
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(snapshots) else { return }
        try? data.write(to: indexFile, options: [.atomic])
    }
}

// MARK: - 对比视图（两张并排 + 读数变化）

struct SnapshotCompareView: View {
    let before: SavedSnapshot
    let after: SavedSnapshot
    let store: SnapshotStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                snapshotThumb(snapshot: before, label: "调前")
                snapshotThumb(snapshot: after, label: "调后")
            }
            VStack(alignment: .leading, spacing: 8) {
                deltaRow(label: "清晰度",
                         before: "\(Int(before.metrics.sharpness))",
                         after: "\(Int(after.metrics.sharpness))",
                         delta: intDelta(after.metrics.sharpness - before.metrics.sharpness))
                deltaRow(label: "人脸曝光",
                         before: faceText(before.metrics),
                         after: faceText(after.metrics),
                         delta: faceDelta(before.metrics, after.metrics))
                deltaRow(label: "高光溢出",
                         before: percentText(before.metrics.highlightClip),
                         after: percentText(after.metrics.highlightClip),
                         delta: percentDelta(after.metrics.highlightClip - before.metrics.highlightClip))
                deltaRow(label: "暗部死黑",
                         before: percentText(before.metrics.shadowClip),
                         after: percentText(after.metrics.shadowClip),
                         delta: percentDelta(after.metrics.shadowClip - before.metrics.shadowClip))
                deltaRow(label: "平均亮度",
                         before: "\(Int(before.metrics.meanLuma))",
                         after: "\(Int(after.metrics.meanLuma))",
                         delta: intDelta(after.metrics.meanLuma - before.metrics.meanLuma))
            }
        }
    }

    private func snapshotThumb(snapshot: SavedSnapshot, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let image = store.image(for: snapshot) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .cornerRadius(8)
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.white.opacity(0.08))
                    .aspectRatio(4 / 3, contentMode: .fit)
            }
            HStack(spacing: 6) {
                Text(label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(MonitorTheme.textPrimary)
                Text(snapshot.date, style: .time)
                    .font(.system(size: 12))
                    .foregroundColor(MonitorTheme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func deltaRow(label: String, before: String, after: String, delta: String) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(MonitorTheme.textPrimary)
                .frame(width: 64, alignment: .leading)
            Text(before)
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(MonitorTheme.textSecondary)
            Text("→")
                .font(.system(size: 13))
                .foregroundColor(MonitorTheme.textSecondary)
            Text(after)
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(MonitorTheme.textPrimary)
            Spacer()
            Text(delta)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundColor(MonitorTheme.textSecondary)
        }
    }

    private func faceText(_ m: FrameMetrics) -> String {
        m.faceFound ? "\(Int(m.faceLuma))" : "无脸"
    }

    private func faceDelta(_ a: FrameMetrics, _ b: FrameMetrics) -> String {
        guard a.faceFound, b.faceFound else { return "—" }
        return intDelta(b.faceLuma - a.faceLuma)
    }

    private func percentText(_ v: Float) -> String {
        String(format: "%.1f%%", v * 100)
    }

    private func percentDelta(_ d: Float) -> String {
        let pp = d * 100
        if abs(pp) < 0.05 { return "没变" }
        return String(format: "%@%.1f", pp > 0 ? "+" : "−", abs(pp))
    }

    private func intDelta(_ d: Float) -> String {
        let v = Int(d.rounded())
        if v == 0 { return "没变" }
        return v > 0 ? "+\(v)" : "−\(abs(v))"
    }
}

/// 只有一张时：显示它，等第二张。
struct SnapshotSingleView: View {
    let snapshot: SavedSnapshot
    let store: SnapshotStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let image = store.image(for: snapshot) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .cornerRadius(8)
            }
            HStack(spacing: 6) {
                Text("调前")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(MonitorTheme.textPrimary)
                Text(snapshot.date, style: .time)
                    .font(.system(size: 12))
                    .foregroundColor(MonitorTheme.textSecondary)
                Spacer()
                Text("清晰度 \(Int(snapshot.metrics.sharpness))")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(MonitorTheme.textSecondary)
            }
            Text("调完再存一张，就能并排对比读数变化")
                .font(.system(size: 12))
                .foregroundColor(MonitorTheme.textSecondary)
        }
    }
}
