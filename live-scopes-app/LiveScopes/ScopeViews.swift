import SwiftUI

// MARK: - 波形图（亮度 / RGB 分量）

enum WaveformMode: String, CaseIterable {
    case luma
    case parade

    var label: String {
        switch self {
        case .luma: return "亮度波形"
        case .parade: return "RGB 分量"
        }
    }
}

struct WaveformView: View {
    let data: ScopeData?
    let mode: WaveformMode

    var body: some View {
        Canvas { context, size in
            // 刻度网格：0 / 25 / 50 / 75 / 100 IRE
            for ire in [0, 25, 50, 75, 100] {
                let y = size.height * (1 - CGFloat(ire) / 100)
                var path = Path()
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(path, with: .color(.white.opacity(ire == 0 || ire == 100 ? 0.45 : 0.18)), lineWidth: 0.5)
                context.draw(
                    Text("\(ire)").font(.system(size: 9)).foregroundColor(.white.opacity(0.6)),
                    at: CGPoint(x: 14, y: max(6, y - 7))
                )
            }
            guard let data else { return }
            let colW = size.width / CGFloat(ScopeEngine.waveformColumns)
            let rowH = size.height / CGFloat(ScopeEngine.waveformRows)
            switch mode {
            case .luma:
                drawWave(context: &context, grid: data.waveformLuma, size: size, colW: colW, rowH: rowH, color: .green, xOffset: 0, width: size.width)
            case .parade:
                let third = size.width / 3
                drawWave(context: &context, grid: data.waveformR, size: size, colW: colW / 3, rowH: rowH, color: .red, xOffset: 0, width: third)
                drawWave(context: &context, grid: data.waveformG, size: size, colW: colW / 3, rowH: rowH, color: .green, xOffset: third, width: third)
                drawWave(context: &context, grid: data.waveformB, size: size, colW: colW / 3, rowH: rowH, color: .blue, xOffset: third * 2, width: third)
            }
        }
    }

    private func drawWave(context: inout GraphicsContext, grid: [[Float]], size: CGSize, colW: CGFloat, rowH: CGFloat, color: Color, xOffset: CGFloat, width: CGFloat) {
        for (col, column) in grid.enumerated() {
            for (row, density) in column.enumerated() where density > 0.02 {
                let x = xOffset + CGFloat(col) * colW
                let y = size.height - CGFloat(row + 1) * rowH
                let rect = CGRect(x: x, y: y, width: max(1, colW), height: rowH + 0.5)
                context.fill(Path(rect), with: .color(color.opacity(0.2 + 0.8 * Double(density))))
            }
        }
    }
}

// MARK: - 矢量示波器（带肤色线和 R/G/B 目标圈）

struct VectorscopeView: View {
    let data: ScopeData?

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) / 2 - 4
            // 外圈 + 十字
            context.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)), with: .color(.white.opacity(0.5)), lineWidth: 0.75)
            var cross = Path()
            cross.move(to: CGPoint(x: center.x - radius, y: center.y))
            cross.addLine(to: CGPoint(x: center.x + radius, y: center.y))
            cross.move(to: CGPoint(x: center.x, y: center.y - radius))
            cross.addLine(to: CGPoint(x: center.x, y: center.y + radius))
            context.stroke(cross, with: .color(.white.opacity(0.25)), lineWidth: 0.5)
            // 肤色线：123°（从中心往 11 点钟方向）
            let angle = 123.0 * Double.pi / 180
            let skinEnd = CGPoint(
                x: center.x + radius * CGFloat(cos(angle)),
                y: center.y - radius * CGFloat(sin(angle))
            )
            var skin = Path()
            skin.move(to: center)
            skin.addLine(to: skinEnd)
            context.stroke(skin, with: .color(.orange.opacity(0.8)), lineWidth: 1)
            context.draw(Text("肤色").font(.system(size: 9)).foregroundColor(.orange.opacity(0.9)), at: CGPoint(x: skinEnd.x, y: skinEnd.y))
            // R/G/B/C/M/Y 目标圈（按纯色算出的位置，不是死记的角度）
            for (label, rgb) in [("R", (255, 0, 0)), ("G", (0, 255, 0)), ("B", (0, 0, 255)),
                                 ("Y", (255, 255, 0)), ("C", (0, 255, 255)), ("M", (255, 0, 255))] {
                let y = 0.299 * Double(rgb.0) + 0.587 * Double(rgb.1) + 0.114 * Double(rgb.2)
                let u = Double(rgb.2) - y
                let v = Double(rgb.0) - y
                let px = center.x + radius * CGFloat(u / 255)
                let py = center.y - radius * CGFloat(v / 255)
                context.stroke(Path(ellipseIn: CGRect(x: px - 5, y: py - 5, width: 10, height: 10)), with: .color(.white.opacity(0.55)), lineWidth: 0.75)
                context.draw(Text(label).font(.system(size: 9)).foregroundColor(.white.opacity(0.7)), at: CGPoint(x: px, y: py - 11))
            }
            guard let data else { return }
            // 采样点
            let cell = CGSize(width: size.width / CGFloat(ScopeEngine.vectorSize), height: size.height / CGFloat(ScopeEngine.vectorSize))
            for gx in 0..<ScopeEngine.vectorSize {
                for gy in 0..<ScopeEngine.vectorSize {
                    let density = data.vectorscope[gx][gy]
                    guard density > 0.02 else { continue }
                    let rect = CGRect(
                        x: CGFloat(gx) * cell.width,
                        y: CGFloat(ScopeEngine.vectorSize - 1 - gy) * cell.height,
                        width: max(1, cell.width), height: max(1, cell.height)
                    )
                    context.fill(Path(rect), with: .color(.cyan.opacity(0.25 + 0.75 * Double(density))))
                }
            }
        }
    }
}

// MARK: - 直方图（亮度 / RGB）

enum HistogramMode: String, CaseIterable {
    case luma
    case rgb

    var label: String {
        switch self {
        case .luma: return "亮度直方图"
        case .rgb: return "RGB 直方图"
        }
    }
}

struct HistogramView: View {
    let data: ScopeData?
    let mode: HistogramMode

    var body: some View {
        Canvas { context, size in
            // 底线
            var base = Path()
            base.move(to: CGPoint(x: 0, y: size.height - 0.5))
            base.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
            context.stroke(base, with: .color(.white.opacity(0.4)), lineWidth: 0.5)
            guard let data else { return }
            let barW = size.width / 256
            switch mode {
            case .luma:
                drawHist(context: &context, hist: data.histogramLuma, size: size, barW: barW, color: .white)
            case .rgb:
                drawHist(context: &context, hist: data.histogramR, size: size, barW: barW, color: .red.opacity(0.75))
                drawHist(context: &context, hist: data.histogramG, size: size, barW: barW, color: .green.opacity(0.75))
                drawHist(context: &context, hist: data.histogramB, size: size, barW: barW, color: .blue.opacity(0.75))
            }
        }
    }

    private func drawHist(context: inout GraphicsContext, hist: [Float], size: CGSize, barW: CGFloat, color: Color) {
        for (bin, value) in hist.enumerated() where value > 0.01 {
            let h = CGFloat(value) * size.height
            let rect = CGRect(x: CGFloat(bin) * barW, y: size.height - h, width: max(1, barW), height: h)
            context.fill(Path(rect), with: .color(color))
        }
    }
}
