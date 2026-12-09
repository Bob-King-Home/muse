import SwiftUI

/// 实时读数仪表盘（v2.4 主界面）：扩展每 0.2 秒算一组数走 /metrics 过来，
/// 这里只管显示——数值、状态词、一行短提示。定位卡那套不做，波形图拿掉了。
///
/// 阈值都是参考值（真机未校准），界面底部标明。
struct ReadingsDashboardView: View {
    let metrics: FrameMetrics?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MonitorTheme.sectionHeader("实时读数")
            VStack(alignment: .leading, spacing: 14) {
                if let metrics {
                    sharpnessBlock(metrics)
                    Divider().background(MonitorTheme.hairline)
                    readingRow(label: "人脸曝光", value: faceValue(metrics), status: faceStatus(metrics))
                    readingRow(label: "偏色", value: castValue(metrics), status: castStatus(metrics))
                    readingRow(label: "高光溢出", value: String(format: "%.1f%%", metrics.highlightClip * 100), status: clipStatus(metrics.highlightClip, tip: "高光溢出——降一点曝光"))
                    readingRow(label: "暗部死黑", value: String(format: "%.1f%%", metrics.shadowClip * 100), status: clipStatus(metrics.shadowClip, tip: "暗部死黑——提一点亮度"))
                    readingRow(label: "平均亮度", value: "\(Int(metrics.meanLuma))", status: lumaStatus(metrics.meanLuma))
                } else {
                    Text("等画面…抓屏开始后读数每 0.2 秒刷新一次")
                        .font(.system(size: 14))
                        .foregroundColor(MonitorTheme.textSecondary)
                        .padding(.vertical, 24)
                }
                Text("清晰度、人脸亮度阈值是参考值，以实际画面为准")
                    .font(.system(size: 11))
                    .foregroundColor(MonitorTheme.textSecondary)
            }
            .padding(14)
            .background(MonitorTheme.panel)
            .cornerRadius(12)
        }
    }

    // MARK: - 清晰度大表

    private func sharpnessBlock(_ m: FrameMetrics) -> some View {
        let s = ReadingStatus.sharpness(m.sharpness)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("清晰度")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(MonitorTheme.textPrimary)
                Spacer()
                Text("\(Int(m.sharpness))")
                    .font(.system(size: 52, weight: .bold, design: .monospaced))
                    .foregroundColor(s.color)
                    .minimumScaleFactor(0.7)
                Text(s.word)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(s.color)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.white.opacity(0.15))
                        .frame(height: 6)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(s.color)
                        .frame(width: geo.size.width * CGFloat(min(100, max(0, m.sharpness)) / 100), height: 6)
                }
            }
            .frame(height: 6)
            Text(s.tip)
                .font(.system(size: 13))
                .foregroundColor(MonitorTheme.textSecondary)
        }
    }

    // MARK: - 一行读数：标签 + 数值 + 状态词 + 短提示

    private func readingRow(label: String, value: String, status: (word: String, color: Color, tip: String)) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(label)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(MonitorTheme.textPrimary)
                Spacer()
                Text(value)
                    .font(.system(size: 17, weight: .semibold, design: .monospaced))
                    .foregroundColor(MonitorTheme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(status.word)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(status.color)
                    .frame(minWidth: 44, alignment: .trailing)
            }
            Text(status.tip)
                .font(.system(size: 12))
                .foregroundColor(MonitorTheme.textSecondary)
        }
    }

    // MARK: - 各行数值与状态

    private func faceValue(_ m: FrameMetrics) -> String {
        guard m.faceFound else { return "没找到人脸" }
        var text = "\(Int(m.faceLuma))"
        if m.faceCastDirection != .none {
            text += " · \(m.faceCastDirection.label)\(Int(m.faceCastAmount))"
        }
        return text
    }

    private func faceStatus(_ m: FrameMetrics) -> (word: String, color: Color, tip: String) {
        guard m.faceFound else {
            return ("—", MonitorTheme.textSecondary, "把人脸露出来再测")
        }
        return ReadingStatus.faceLuma(m.faceLuma)
    }

    private func castValue(_ m: FrameMetrics) -> String {
        guard m.castDirection != .none else { return "正常" }
        return "\(m.castDirection.label) \(Int(m.castAmount))"
    }

    private func castStatus(_ m: FrameMetrics) -> (word: String, color: Color, tip: String) {
        guard m.castDirection != .none else {
            return ("正常", MonitorTheme.accentSoft, "色彩正常")
        }
        return ("偏色", MonitorTheme.amber, "偏色——先查灯光色温和白平衡")
    }

    private func clipStatus(_ clip: Float, tip: String) -> (word: String, color: Color, tip: String) {
        if clip > 0.05 { return ("严重", .red, tip) }
        if clip > 0.02 { return ("注意", MonitorTheme.amber, tip) }
        return ("正常", MonitorTheme.accentSoft, "正常")
    }

    private func lumaStatus(_ luma: Float) -> (word: String, color: Color, tip: String) {
        if luma < 45 { return ("偏暗", MonitorTheme.amber, "整体偏暗——提一点曝光或补光") }
        if luma > 200 { return ("偏亮", .red, "整体偏亮——降一点曝光") }
        return ("正常", MonitorTheme.accentSoft, "亮度正常")
    }
}

/// 各读数的状态词 + 颜色 + 短提示（纯函数，小窗图和仪表盘共用同一套口径）。
enum ReadingStatus {
    /// 清晰度：>60 清晰、30–60 偏糊、<30 很糊（参考值）
    static func sharpness(_ score: Float) -> (word: String, color: Color, tip: String) {
        if score > 60 { return ("清晰", MonitorTheme.accentSoft, "画面够锐，继续看") }
        if score >= 30 { return ("偏糊", MonitorTheme.amber, "偏糊——先查码率") }
        return ("很糊", .red, "很糊——先查码率和网速")
    }

    /// 人脸亮度：<60 偏暗、>200 过曝
    static func faceLuma(_ luma: Float) -> (word: String, color: Color, tip: String) {
        if luma < 60 { return ("偏暗", MonitorTheme.amber, "人脸偏暗——先查灯光") }
        if luma > 200 { return ("过曝", .red, "人脸过曝——先降曝光") }
        return ("正常", MonitorTheme.accentSoft, "人脸亮度正常")
    }
}
