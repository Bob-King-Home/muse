import CoreGraphics
import UIKit

/// 把 ScopeData 画成一张图（跑在广播扩展里，CoreGraphics 手绘，不用 SwiftUI）。
/// 画布 720×540（4:3，和预览面板比例一致）。
///
/// v2.4（用户拍板）：亮度波形拿掉，主界面是实时读数。扩展按用户选的档位画——
/// 读数档画 compact 版读数图（清晰度大数字 + 人脸 + 偏色 + 溢出，喂给小窗），
/// 矢量/直方图档整张只画一种，当佐证。建议句子不 baked 进图里，走 /health
/// 传给主 App，显示在预览图下方的正常文字里；小窗里只有图本身。
enum ScopeImageRenderer {
    static let canvasSize = CGSize(width: 720, height: 540)

    static func render(data: ScopeData, kind: FloatingScopeKind) -> CGImage? {
        let size = canvasSize
        // 强制 scale 1、opaque：扩展进程内存很严，别让系统按屏幕倍率（3x）渲染出大图
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { context in
            let cg = context.cgContext
            // 纯黑底
            cg.setFillColor(UIColor.black.cgColor)
            cg.fill(CGRect(origin: .zero, size: size))
            switch kind {
            case .readings:
                drawReadings(cg, data: data, rect: CGRect(x: 12, y: 12, width: 696, height: 516))
            case .vectorscope:
                drawVectorscope(cg, data: data, rect: CGRect(x: 102, y: 12, width: 516, height: 516))
            case .histogram:
                drawHistogram(cg, data: data, rect: CGRect(x: 12, y: 12, width: 696, height: 516))
            }
        }
        return image.cgImage
    }

    // MARK: - 实时读数（小窗里的大数字）

    /// compact 版读数图：上面是清晰度大数字 + 状态词 + 进度条，
    /// 下面五行人脸曝光 / 偏色 / 高光溢出 / 暗部死黑 / 平均亮度。
    /// 数字和主 App 仪表盘是同一组数（都走 ScopeData），不会两边对不上。
    private static func drawReadings(_ cg: CGContext, data: ScopeData, rect: CGRect) {
        let score = data.sharpness
        let (sharpWord, sharpColor) = sharpnessStatus(score)
        // 大数字：标签 + 分数 + 状态词
        drawText("清晰度", at: CGPoint(x: rect.minX, y: rect.minY), size: 24, color: .white.withAlphaComponent(0.7))
        drawText("\(Int(score))", at: CGPoint(x: rect.minX, y: rect.minY + 30), size: 110, color: sharpColor, bold: true, mono: true)
        drawText(sharpWord, at: CGPoint(x: rect.minX + 280, y: rect.minY + 96), size: 44, color: sharpColor, bold: true)
        // 进度条：分数越长条越长
        let barY = rect.minY + 168
        cg.setFillColor(UIColor.white.withAlphaComponent(0.15).cgColor)
        cg.fill(CGRect(x: rect.minX, y: barY, width: rect.width, height: 14))
        cg.setFillColor(sharpColor.cgColor)
        cg.fill(CGRect(x: rect.minX, y: barY, width: rect.width * CGFloat(score / 100), height: 14))
        // 分隔线
        cg.setFillColor(UIColor.white.withAlphaComponent(0.15).cgColor)
        cg.fill(CGRect(x: rect.minX, y: rect.minY + 200, width: rect.width, height: 1))
        // 五行读数：标签 + 数值（没找到人脸就老实写出来，不编数）
        let faceValue: (String, UIColor)
        if data.faceFound {
            let (word, color) = lumaStatus(data.faceLuma)
            faceValue = ("\(Int(data.faceLuma))  \(word)", color)
        } else {
            faceValue = ("没找到人脸", .white.withAlphaComponent(0.5))
        }
        let castValue: (String, UIColor) = data.castDirection == .none
            ? ("正常", UIColor(red: 0, green: 0.85, blue: 0.45, alpha: 1))
            : ("\(data.castDirection.label) \(Int(data.castAmount))", MonitorAmber)
        let rows: [(label: String, value: String, color: UIColor)] = [
            ("人脸曝光", faceValue.0, faceValue.1),
            ("偏色", castValue.0, castValue.1),
            ("高光溢出", String(format: "%.1f%%", data.highlightClip * 100), clipColor(data.highlightClip)),
            ("暗部死黑", String(format: "%.1f%%", data.shadowClip * 100), clipColor(data.shadowClip)),
            ("平均亮度", "\(Int(data.meanLuma))  \(lumaStatus(data.meanLuma).0)", lumaStatus(data.meanLuma).1),
        ]
        let valueX = rect.minX + 170
        for (i, row) in rows.enumerated() {
            let y = rect.minY + 216 + CGFloat(i) * 56
            drawText(row.label, at: CGPoint(x: rect.minX, y: y), size: 22, color: .white)
            drawText(row.value, at: CGPoint(x: valueX, y: y - 2), size: 26, color: row.color, bold: true, mono: true)
        }
        drawText("清晰度阈值是参考值，以实际画面为准", at: CGPoint(x: rect.minX, y: rect.minY + 496), size: 13, color: .white.withAlphaComponent(0.5))
    }

    /// 清晰度状态：>60 清晰、30–60 偏糊、<30 很糊（参考值）
    private static func sharpnessStatus(_ score: Float) -> (String, UIColor) {
        if score > 60 { return ("清晰", UIColor(red: 0, green: 0.85, blue: 0.45, alpha: 1)) }
        if score >= 30 { return ("偏糊", MonitorAmber) }
        return ("很糊", UIColor(red: 1.0, green: 0.45, blue: 0.38, alpha: 1))
    }

    /// 亮度状态：<60 偏暗、>200 过曝，中间正常
    private static func lumaStatus(_ luma: Float) -> (String, UIColor) {
        if luma < 60 { return ("偏暗", MonitorAmber) }
        if luma > 200 { return ("过曝", UIColor(red: 1.0, green: 0.45, blue: 0.38, alpha: 1)) }
        return ("正常", UIColor(red: 0, green: 0.85, blue: 0.45, alpha: 1))
    }

    /// 琥珀色（和主 App 的 MonitorTheme.amber 同色）
    private static let MonitorAmber = UIColor(red: 0.85, green: 0.62, blue: 0.25, alpha: 1)

    // MARK: - 矢量示波器

    private static func drawVectorscope(_ cg: CGContext, data: ScopeData, rect: CGRect) {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2 - 6
        // 外圈 + 十字（线加粗，圈够大才看得清）
        cg.setStrokeColor(UIColor.white.withAlphaComponent(0.6).cgColor)
        cg.setLineWidth(1.5)
        cg.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        cg.setStrokeColor(UIColor.white.withAlphaComponent(0.3).cgColor)
        cg.setLineWidth(1)
        cg.beginPath()
        cg.move(to: CGPoint(x: center.x - radius, y: center.y))
        cg.addLine(to: CGPoint(x: center.x + radius, y: center.y))
        cg.move(to: CGPoint(x: center.x, y: center.y - radius))
        cg.addLine(to: CGPoint(x: center.x, y: center.y + radius))
        cg.strokePath()
        // 肤色线：123°（从中心往 11 点钟方向）
        let angle = 123.0 * Double.pi / 180
        let skinEnd = CGPoint(
            x: center.x + radius * CGFloat(cos(angle)),
            y: center.y - radius * CGFloat(sin(angle))
        )
        cg.setStrokeColor(UIColor.orange.withAlphaComponent(0.85).cgColor)
        cg.setLineWidth(2)
        cg.beginPath()
        cg.move(to: center)
        cg.addLine(to: skinEnd)
        cg.strokePath()
        // “肤色”标在线的中段（不标在端点，不然和左上的 R 目标圈撞在一起）
        let skinLabel = CGPoint(
            x: center.x + (skinEnd.x - center.x) * 0.7 - 8,
            y: center.y + (skinEnd.y - center.y) * 0.7 - 6
        )
        drawText("肤色", at: skinLabel, size: 13, color: .orange.withAlphaComponent(0.9))
        // R/G/B/C/M/Y 目标圈（按纯色算出的位置，不是死记的角度）
        for (label, rgb) in [("R", (255, 0, 0)), ("G", (0, 255, 0)), ("B", (0, 0, 255)),
                             ("Y", (255, 255, 0)), ("C", (0, 255, 255)), ("M", (255, 0, 255))] {
            let y = 0.299 * Double(rgb.0) + 0.587 * Double(rgb.1) + 0.114 * Double(rgb.2)
            let u = Double(rgb.2) - y
            let v = Double(rgb.0) - y
            let px = center.x + radius * CGFloat(u / 255)
            let py = center.y - radius * CGFloat(v / 255)
            cg.setStrokeColor(UIColor.white.withAlphaComponent(0.6).cgColor)
            cg.setLineWidth(1)
            cg.strokeEllipse(in: CGRect(x: px - 7, y: py - 7, width: 14, height: 14))
            drawText(label, at: CGPoint(x: px - 5, y: py - 24), size: 14, color: .white.withAlphaComponent(0.75))
        }
        // 采样点
        let cellW = rect.width / CGFloat(ScopeEngine.vectorSize)
        let cellH = rect.height / CGFloat(ScopeEngine.vectorSize)
        for gx in 0..<ScopeEngine.vectorSize {
            for gy in 0..<ScopeEngine.vectorSize {
                let density = data.vectorscope[gx][gy]
                guard density > 0.02 else { continue }
                let x = rect.minX + CGFloat(gx) * cellW
                // gy 越大 V 越大，在越上面
                let y = rect.maxY - CGFloat(gy + 1) * cellH
                cg.setFillColor(UIColor.cyan.withAlphaComponent(0.3 + 0.7 * CGFloat(density)).cgColor)
                cg.fill(CGRect(x: x, y: y, width: max(1, cellW), height: max(1, cellH)))
            }
        }
    }

    // MARK: - 直方图

    private static func drawHistogram(_ cg: CGContext, data: ScopeData, rect: CGRect) {
        // 底线
        cg.setStrokeColor(UIColor.white.withAlphaComponent(0.5).cgColor)
        cg.setLineWidth(1)
        cg.beginPath()
        cg.move(to: CGPoint(x: rect.minX, y: rect.maxY - 0.5))
        cg.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - 0.5))
        cg.strokePath()
        let barW = rect.width / 256
        drawHistBars(cg, hist: data.histogramR, rect: rect, barW: barW, color: .red.withAlphaComponent(0.8))
        drawHistBars(cg, hist: data.histogramG, rect: rect, barW: barW, color: .green.withAlphaComponent(0.8))
        drawHistBars(cg, hist: data.histogramB, rect: rect, barW: barW, color: .blue.withAlphaComponent(0.8))
    }

    private static func drawHistBars(_ cg: CGContext, hist: [Float], rect: CGRect, barW: CGFloat, color: UIColor) {
        for (bin, value) in hist.enumerated() where value > 0.01 {
            let h = CGFloat(value) * rect.height
            cg.setFillColor(color.cgColor)
            cg.fill(CGRect(x: rect.minX + CGFloat(bin) * barW, y: rect.maxY - h, width: max(1, barW), height: h))
        }
    }

    /// 溢出数值的颜色：正常白，超 2% 琥珀，超 5% 柔红——只换数值本身的颜色，不写红字句子
    private static func clipColor(_ clip: Float) -> UIColor {
        if clip > 0.05 { return UIColor(red: 1.0, green: 0.45, blue: 0.38, alpha: 1) }
        if clip > 0.02 { return UIColor(red: 1.0, green: 0.72, blue: 0.2, alpha: 1) }
        return .white
    }

    // MARK: - 文字

    private static func drawText(_ string: String, at point: CGPoint, size: CGFloat, color: UIColor, bold: Bool = false, mono: Bool = false) {
        let font: UIFont
        if mono {
            font = UIFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
        } else {
            font = bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size)
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        (string as NSString).draw(at: point, withAttributes: attrs)
    }
}
