import CoreGraphics
import UIKit

/// 把 ScopeData 画成一张示波器组合图（跑在广播扩展里，CoreGraphics 手绘，不用 SwiftUI）。
/// 画布 480×360：组合模式是上半波形、下半左矢量、右溢出数字；
/// 单种类模式整张只画一种。画法和主 App 的 ScopeViews 保持一致（同一个方向、同一套刻度）。
enum ScopeImageRenderer {
    static let canvasSize = CGSize(width: 480, height: 360)

    static func render(data: ScopeData, kind: FloatingScopeKind, waveformMode: FloatingWaveformMode, advice: ScopeAdvice? = nil) -> CGImage? {
        let size = canvasSize
        // 强制 scale 1、opaque：扩展进程内存很严，别让系统按屏幕倍率（3x）渲染出 1440×1080 的大图
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { context in
            let cg = context.cgContext
            // 黑底
            cg.setFillColor(UIColor.black.cgColor)
            cg.fill(CGRect(origin: .zero, size: size))
            switch kind {
            case .combo:
                drawWaveform(cg, data: data, mode: waveformMode, rect: CGRect(x: 8, y: 8, width: 464, height: 190))
                drawVectorscope(cg, data: data, rect: CGRect(x: 8, y: 206, width: 146, height: 146))
                drawClipNumbers(cg, data: data, advice: advice, rect: CGRect(x: 162, y: 206, width: 310, height: 146))
            case .waveform:
                drawWaveform(cg, data: data, mode: waveformMode, rect: CGRect(x: 8, y: 8, width: 464, height: 344))
            case .vectorscope:
                drawVectorscope(cg, data: data, rect: CGRect(x: 68, y: 8, width: 344, height: 344))
            case .histogram:
                drawHistogram(cg, data: data, rect: CGRect(x: 8, y: 8, width: 464, height: 344))
            }
        }
        return image.cgImage
    }

    // MARK: - 波形图

    private static func drawWaveform(_ cg: CGContext, data: ScopeData, mode: FloatingWaveformMode, rect: CGRect) {
        // 刻度网格：0 / 25 / 50 / 75 / 100 IRE
        for ire in [0, 25, 50, 75, 100] {
            let y = rect.maxY - CGFloat(ire) / 100 * rect.height
            cg.setStrokeColor(UIColor.white.withAlphaComponent(ire == 0 || ire == 100 ? 0.45 : 0.18).cgColor)
            cg.setLineWidth(0.5)
            cg.beginPath()
            cg.move(to: CGPoint(x: rect.minX, y: y))
            cg.addLine(to: CGPoint(x: rect.maxX, y: y))
            cg.strokePath()
            drawText("\(ire)", at: CGPoint(x: rect.minX + 2, y: max(rect.minY, y - 13)), size: 10, color: .white.withAlphaComponent(0.6))
        }
        let rowH = rect.height / CGFloat(ScopeEngine.waveformRows)
        switch mode {
        case .luma:
            let colW = rect.width / CGFloat(ScopeEngine.waveformColumns)
            drawWaveGrid(cg, grid: data.waveformLuma, rect: rect, colW: colW, rowH: rowH, color: UIColor(red: 0, green: 0.9, blue: 0.4, alpha: 1), xOffset: rect.minX)
        case .parade:
            let third = rect.width / 3
            let colW = third / CGFloat(ScopeEngine.waveformColumns)
            drawWaveGrid(cg, grid: data.waveformR, rect: rect, colW: colW, rowH: rowH, color: .red, xOffset: rect.minX)
            drawWaveGrid(cg, grid: data.waveformG, rect: rect, colW: colW, rowH: rowH, color: .green, xOffset: rect.minX + third)
            drawWaveGrid(cg, grid: data.waveformB, rect: rect, colW: colW, rowH: rowH, color: .blue, xOffset: rect.minX + third * 2)
        }
    }

    private static func drawWaveGrid(_ cg: CGContext, grid: [[Float]], rect: CGRect, colW: CGFloat, rowH: CGFloat, color: UIColor, xOffset: CGFloat) {
        for (col, column) in grid.enumerated() {
            for (row, density) in column.enumerated() where density > 0.02 {
                let x = xOffset + CGFloat(col) * colW
                // 行 0 是黑（0 IRE），在最下面；行 99 是白（100 IRE），在最上面
                let y = rect.maxY - CGFloat(row + 1) * rowH
                cg.setFillColor(color.withAlphaComponent(0.2 + 0.8 * CGFloat(density)).cgColor)
                cg.fill(CGRect(x: x, y: y, width: max(1, colW), height: rowH + 0.5))
            }
        }
    }

    // MARK: - 矢量示波器

    private static func drawVectorscope(_ cg: CGContext, data: ScopeData, rect: CGRect) {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2 - 4
        // 外圈 + 十字
        cg.setStrokeColor(UIColor.white.withAlphaComponent(0.5).cgColor)
        cg.setLineWidth(0.75)
        cg.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        cg.setStrokeColor(UIColor.white.withAlphaComponent(0.25).cgColor)
        cg.setLineWidth(0.5)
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
        cg.setStrokeColor(UIColor.orange.withAlphaComponent(0.8).cgColor)
        cg.setLineWidth(1)
        cg.beginPath()
        cg.move(to: center)
        cg.addLine(to: skinEnd)
        cg.strokePath()
        drawText("肤色", at: CGPoint(x: skinEnd.x - 6, y: skinEnd.y - 6), size: 10, color: .orange.withAlphaComponent(0.9))
        // R/G/B/C/M/Y 目标圈（按纯色算出的位置，不是死记的角度）
        for (label, rgb) in [("R", (255, 0, 0)), ("G", (0, 255, 0)), ("B", (0, 0, 255)),
                             ("Y", (255, 255, 0)), ("C", (0, 255, 255)), ("M", (255, 0, 255))] {
            let y = 0.299 * Double(rgb.0) + 0.587 * Double(rgb.1) + 0.114 * Double(rgb.2)
            let u = Double(rgb.2) - y
            let v = Double(rgb.0) - y
            let px = center.x + radius * CGFloat(u / 255)
            let py = center.y - radius * CGFloat(v / 255)
            cg.setStrokeColor(UIColor.white.withAlphaComponent(0.55).cgColor)
            cg.setLineWidth(0.75)
            cg.strokeEllipse(in: CGRect(x: px - 5, y: py - 5, width: 10, height: 10))
            drawText(label, at: CGPoint(x: px - 3, y: py - 16), size: 10, color: .white.withAlphaComponent(0.7))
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
                cg.setFillColor(UIColor.cyan.withAlphaComponent(0.25 + 0.75 * CGFloat(density)).cgColor)
                cg.fill(CGRect(x: x, y: y, width: max(1, cellW), height: max(1, cellH)))
            }
        }
    }

    // MARK: - 直方图

    private static func drawHistogram(_ cg: CGContext, data: ScopeData, rect: CGRect) {
        // 底线
        cg.setStrokeColor(UIColor.white.withAlphaComponent(0.4).cgColor)
        cg.setLineWidth(0.5)
        cg.beginPath()
        cg.move(to: CGPoint(x: rect.minX, y: rect.maxY - 0.5))
        cg.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - 0.5))
        cg.strokePath()
        let barW = rect.width / 256
        drawHistBars(cg, hist: data.histogramR, rect: rect, barW: barW, color: .red.withAlphaComponent(0.75))
        drawHistBars(cg, hist: data.histogramG, rect: rect, barW: barW, color: .green.withAlphaComponent(0.75))
        drawHistBars(cg, hist: data.histogramB, rect: rect, barW: barW, color: .blue.withAlphaComponent(0.75))
    }

    private static func drawHistBars(_ cg: CGContext, hist: [Float], rect: CGRect, barW: CGFloat, color: UIColor) {
        for (bin, value) in hist.enumerated() where value > 0.01 {
            let h = CGFloat(value) * rect.height
            cg.setFillColor(color.cgColor)
            cg.fill(CGRect(x: rect.minX + CGFloat(bin) * barW, y: rect.maxY - h, width: max(1, barW), height: h))
        }
    }

    // MARK: - 溢出数字 + 一句话建议

    private static func drawClipNumbers(_ cg: CGContext, data: ScopeData, advice: ScopeAdvice?, rect: CGRect) {
        let highlight = String(format: "高光溢出 %.1f%%", data.highlightClip * 100)
        let shadow = String(format: "暗部死黑 %.1f%%", data.shadowClip * 100)
        let mean = "平均亮度 \(Int(data.meanLuma))"
        drawText(highlight, at: CGPoint(x: rect.minX, y: rect.minY + 6), size: 20, color: data.highlightClip > 0.02 ? .red : .white, bold: true)
        drawText(shadow, at: CGPoint(x: rect.minX, y: rect.minY + 44), size: 20, color: data.shadowClip > 0.02 ? .red : .white, bold: true)
        drawText(mean, at: CGPoint(x: rect.minX, y: rect.minY + 82), size: 20, color: .white, bold: true)
        // 最下面一行：有建议就显示最严重的一条（超长截断），没有就留原来的提示
        if let advice {
            let color: UIColor
            switch advice.level {
            case .severe: color = .red
            case .notice: color = .orange
            case .good: color = .green
            }
            let text = advice.text.count > 24 ? String(advice.text.prefix(24)) + "…" : advice.text
            drawText(text, at: CGPoint(x: rect.minX, y: rect.minY + 120), size: 13, color: color, bold: true)
        } else {
            drawText("超 2% 标红", at: CGPoint(x: rect.minX, y: rect.minY + 120), size: 12, color: .white.withAlphaComponent(0.55))
        }
    }

    // MARK: - 文字

    private static func drawText(_ string: String, at point: CGPoint, size: CGFloat, color: UIColor, bold: Bool = false) {
        let font = bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        (string as NSString).draw(at: point, withAttributes: attrs)
    }
}
