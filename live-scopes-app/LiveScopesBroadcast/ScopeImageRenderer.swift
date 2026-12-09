import CoreGraphics
import UIKit

/// 把 ScopeData 画成一张示波器组合图（跑在广播扩展里，CoreGraphics 手绘，不用 SwiftUI）。
/// 画布 720×540（4:3，和预览面板比例一致）：组合模式是上半波形、下半左矢量、右数值带；
/// 单种类模式整张只画一种。画法和主 App 的 ScopeViews 保持一致（同一个方向、同一套刻度）。
///
/// 清晰度（v2.3，用户真机反馈旧图 360×270、JPEG 0.6 太糊、线细字小、看不出细节）：
/// 画布 720×540、回环 JPEG 质量 0.85；波形线加粗提亮、矢量示波器放大、数值用等宽大字。
/// 建议句子不再 baked 进图里（以前超长还被截断成“建议提…”），改走本机通道 /health
/// 传给主 App，显示在预览图下方的正常文字里；小窗（PiP）里只有示波器图本身。
enum ScopeImageRenderer {
    static let canvasSize = CGSize(width: 720, height: 540)

    static func render(data: ScopeData, kind: FloatingScopeKind, waveformMode: FloatingWaveformMode) -> CGImage? {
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
            case .combo:
                drawWaveform(cg, data: data, mode: waveformMode, rect: CGRect(x: 12, y: 12, width: 696, height: 296))
                drawVectorscope(cg, data: data, rect: CGRect(x: 12, y: 320, width: 208, height: 208))
                drawNumbersBand(cg, data: data, rect: CGRect(x: 236, y: 320, width: 472, height: 208))
            case .waveform:
                drawWaveform(cg, data: data, mode: waveformMode, rect: CGRect(x: 12, y: 12, width: 696, height: 516))
            case .vectorscope:
                drawVectorscope(cg, data: data, rect: CGRect(x: 102, y: 12, width: 516, height: 516))
            case .histogram:
                drawHistogram(cg, data: data, rect: CGRect(x: 12, y: 12, width: 696, height: 516))
            }
        }
        return image.cgImage
    }

    // MARK: - 波形图

    private static func drawWaveform(_ cg: CGContext, data: ScopeData, mode: FloatingWaveformMode, rect: CGRect) {
        // 刻度网格：0 / 25 / 50 / 75 / 100 IRE（线加粗）
        for ire in [0, 25, 50, 75, 100] {
            let y = rect.maxY - CGFloat(ire) / 100 * rect.height
            let isEdge = ire == 0 || ire == 100
            cg.setStrokeColor(UIColor.white.withAlphaComponent(isEdge ? 0.5 : 0.22).cgColor)
            cg.setLineWidth(isEdge ? 1.0 : 0.75)
            cg.beginPath()
            cg.move(to: CGPoint(x: rect.minX, y: y))
            cg.addLine(to: CGPoint(x: rect.maxX, y: y))
            cg.strokePath()
        }
        let rowH = rect.height / CGFloat(ScopeEngine.waveformRows)
        switch mode {
        case .luma:
            let colW = rect.width / CGFloat(ScopeEngine.waveformColumns)
            drawWaveGrid(cg, grid: data.waveformLuma, rect: rect, colW: colW, rowH: rowH, color: UIColor(red: 0, green: 1.0, blue: 0.45, alpha: 1), xOffset: rect.minX)
        case .parade:
            let third = rect.width / 3
            let colW = third / CGFloat(ScopeEngine.waveformColumns)
            drawWaveGrid(cg, grid: data.waveformR, rect: rect, colW: colW, rowH: rowH, color: UIColor(red: 1.0, green: 0.25, blue: 0.25, alpha: 1), xOffset: rect.minX)
            drawWaveGrid(cg, grid: data.waveformG, rect: rect, colW: colW, rowH: rowH, color: UIColor(red: 0.25, green: 1.0, blue: 0.35, alpha: 1), xOffset: rect.minX + third)
            drawWaveGrid(cg, grid: data.waveformB, rect: rect, colW: colW, rowH: rowH, color: UIColor(red: 0.35, green: 0.55, blue: 1.0, alpha: 1), xOffset: rect.minX + third * 2)
        }
        // 刻度字最后画、压在波形上面，不然波形一密就把“25”这类刻度盖住了
        for ire in [0, 25, 50, 75, 100] {
            let y = rect.maxY - CGFloat(ire) / 100 * rect.height
            drawText("\(ire)", at: CGPoint(x: rect.minX + 4, y: max(rect.minY, y - 20)), size: 15, color: .white.withAlphaComponent(0.65))
        }
    }

    private static func drawWaveGrid(_ cg: CGContext, grid: [[Float]], rect: CGRect, colW: CGFloat, rowH: CGFloat, color: UIColor, xOffset: CGFloat) {
        for (col, column) in grid.enumerated() {
            for (row, density) in column.enumerated() where density > 0.02 {
                let x = xOffset + CGFloat(col) * colW
                // 行 0 是黑（0 IRE），在最下面；行 99 是白（100 IRE），在最上面
                let y = rect.maxY - CGFloat(row + 1) * rowH
                cg.setFillColor(color.withAlphaComponent(0.35 + 0.65 * CGFloat(density)).cgColor)
                cg.fill(CGRect(x: x, y: y, width: max(1, colW), height: rowH + 0.5))
            }
        }
    }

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

    // MARK: - 数值带（干净的三行数字，等宽大字；警告只给数值换个短色，不写大段红字）

    private static func drawNumbersBand(_ cg: CGContext, data: ScopeData, rect: CGRect) {
        // 和矢量示波器之间一条淡竖线，分区干净
        cg.setStrokeColor(UIColor.white.withAlphaComponent(0.15).cgColor)
        cg.setLineWidth(1)
        cg.beginPath()
        cg.move(to: CGPoint(x: rect.minX - 12, y: rect.minY + 4))
        cg.addLine(to: CGPoint(x: rect.minX - 12, y: rect.maxY - 4))
        cg.strokePath()
        // 数值列固定在同一 x 上，左对齐
        let valueX = rect.minX + 150
        let rows: [(label: String, value: String, color: UIColor)] = [
            ("高光溢出", String(format: "%.1f%%", data.highlightClip * 100), clipColor(data.highlightClip)),
            ("暗部死黑", String(format: "%.1f%%", data.shadowClip * 100), clipColor(data.shadowClip)),
            ("平均亮度", "\(Int(data.meanLuma))", .white),
        ]
        for (i, row) in rows.enumerated() {
            let y = rect.minY + 14 + CGFloat(i) * 62
            drawText(row.label, at: CGPoint(x: rect.minX, y: y), size: 22, color: .white)
            drawText(row.value, at: CGPoint(x: valueX, y: y - 2), size: 26, color: row.color, bold: true, mono: true)
        }
        // 底下一行小字说明颜色含义
        drawText("超 2% 标黄，超 5% 标红", at: CGPoint(x: rect.minX, y: rect.maxY - 24), size: 13, color: .white.withAlphaComponent(0.5))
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
