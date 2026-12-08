import CoreGraphics
import Foundation

/// 一帧算出来的示波器数据（CPU 算，320 宽小图，10fps 毫无压力）。
struct ScopeData {
    let sampleWidth: Int
    let sampleHeight: Int
    /// 波形：160 列 × 100 行，行 0 是黑（0 IRE）、行 99 是白（100 IRE），值 0...1 是密度
    let waveformLuma: [[Float]]
    /// RGB 分量 Parade：三组波形，各 160 列 × 100 行
    let waveformR: [[Float]]
    let waveformG: [[Float]]
    let waveformB: [[Float]]
    /// 矢量示波器：128 × 128 网格，值 0...1 是密度
    /// 横轴 U = B−Y，纵轴 V = R−Y（和达芬奇同一个方向）
    let vectorscope: [[Float]]
    /// 直方图：256 档，值 0...1
    let histogramLuma: [Float]
    let histogramR: [Float]
    let histogramG: [Float]
    let histogramB: [Float]
    /// 高光溢出占比（亮度 ≥ 250，接近纯白）
    let highlightClip: Float
    /// 暗部死黑占比（亮度 ≤ 5，接近纯黑）
    let shadowClip: Float
    /// 平均亮度 0...255
    let meanLuma: Float
    /// 平均 R/G/B 0...255（给偏色判断用）
    let meanR: Float
    let meanG: Float
    let meanB: Float
    /// 平均饱和度：每像素 (max(R,G,B) − min(R,G,B)) 的平均值，0 是全灰，越大颜色越艳
    let meanSaturation: Float
    /// 肤色均值相对肤色线（矢量示波器 123°）的角度偏差（度）：
    /// 负 = 往红色方向偏，正 = 往黄色方向偏；肤色像素太少或颜色太淡时为 0
    let skinDeviation: Float
    /// 肤色候选像素占比（0...1）
    let skinRatio: Float
}

/// 示波器计算：纯 CPU，不用 Metal 也够快。
/// 亮度用 BT.601：Y = 0.299R + 0.587G + 0.114B。
enum ScopeEngine {
    static let waveformColumns = 160
    static let waveformRows = 100
    static let vectorSize = 128

    static func compute(rgb: [UInt8], width: Int, height: Int) -> ScopeData {
        let total = width * height
        var waveLuma = Array(repeating: Array(repeating: Float(0), count: waveformRows), count: waveformColumns)
        var waveR = Array(repeating: Array(repeating: Float(0), count: waveformRows), count: waveformColumns)
        var waveG = Array(repeating: Array(repeating: Float(0), count: waveformRows), count: waveformColumns)
        var waveB = Array(repeating: Array(repeating: Float(0), count: waveformRows), count: waveformColumns)
        var vector = Array(repeating: Array(repeating: Float(0), count: vectorSize), count: vectorSize)
        var histLuma = [Float](repeating: 0, count: 256)
        var histR = [Float](repeating: 0, count: 256)
        var histG = [Float](repeating: 0, count: 256)
        var histB = [Float](repeating: 0, count: 256)
        var highlight = 0
        var shadow = 0
        var lumaSum: Float = 0
        var rSum: Float = 0
        var gSum: Float = 0
        var bSum: Float = 0
        var satSum: Float = 0
        var skinUSum: Float = 0
        var skinVSum: Float = 0
        var skinCount = 0

        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 3
                let r = Float(rgb[i])
                let g = Float(rgb[i + 1])
                let b = Float(rgb[i + 2])
                let lum = 0.299 * r + 0.587 * g + 0.114 * b
                lumaSum += lum
                rSum += r
                gSum += g
                bSum += b
                satSum += max(r, g, b) - min(r, g, b)
                // 肤色候选：暖色（R>G≥B）、亮度适中、饱和度适中
                if r > g && g >= b && (r - b) >= 15 && (r - b) <= 110 && lum >= 50 && lum <= 220 {
                    skinUSum += b - lum
                    skinVSum += r - lum
                    skinCount += 1
                }

                let col = min(waveformColumns - 1, x * waveformColumns / width)
                let rowLuma = min(waveformRows - 1, Int(lum * Float(waveformRows) / 256))
                waveLuma[col][rowLuma] += 1
                waveR[col][min(waveformRows - 1, Int(r * Float(waveformRows) / 256))] += 1
                waveG[col][min(waveformRows - 1, Int(g * Float(waveformRows) / 256))] += 1
                waveB[col][min(waveformRows - 1, Int(b * Float(waveformRows) / 256))] += 1

                // 矢量示波器：U = B−Y（横轴），V = R−Y（纵轴）
                let u = b - lum
                let v = r - lum
                let gx = min(vectorSize - 1, max(0, Int((u / 255 * 0.5 + 0.5) * Float(vectorSize - 1))))
                let gy = min(vectorSize - 1, max(0, Int((v / 255 * 0.5 + 0.5) * Float(vectorSize - 1))))
                vector[gx][gy] += 1

                histLuma[min(255, Int(lum))] += 1
                histR[Int(r)] += 1
                histG[Int(g)] += 1
                histB[Int(b)] += 1

                if lum >= 250 { highlight += 1 }
                if lum <= 5 { shadow += 1 }
            }
        }

        // 归一化：除以各自的最大值，画出来亮暗才分明
        func normalize(_ grid: [[Float]]) -> [[Float]] {
            var maxV: Float = 1
            for col in grid { for v in col { if v > maxV { maxV = v } } }
            return grid.map { $0.map { $0 / maxV } }
        }
        func normalizeHist(_ hist: [Float]) -> [Float] {
            let maxV = max(1, hist.max() ?? 1)
            return hist.map { $0 / maxV }
        }

        // 肤色均值相对肤色线（矢量示波器 123°）的角度偏差：
        // 肤色像素够多、颜色够浓才算，否则为 0（不判断）
        var skinDeviation: Float = 0
        if skinCount > 0 {
            let meanU = skinUSum / Float(skinCount)
            let meanV = skinVSum / Float(skinCount)
            let magnitude = (meanU * meanU + meanV * meanV).squareRoot()
            if magnitude >= 18 {
                let angle = atan2(meanV, meanU) * 180 / Float.pi
                var dev = angle - 123
                while dev > 180 { dev -= 360 }
                while dev < -180 { dev += 360 }
                skinDeviation = dev
            }
        }

        return ScopeData(
            sampleWidth: width,
            sampleHeight: height,
            waveformLuma: normalize(waveLuma),
            waveformR: normalize(waveR),
            waveformG: normalize(waveG),
            waveformB: normalize(waveB),
            vectorscope: normalize(vector),
            histogramLuma: normalizeHist(histLuma),
            histogramR: normalizeHist(histR),
            histogramG: normalizeHist(histG),
            histogramB: normalizeHist(histB),
            highlightClip: total > 0 ? Float(highlight) / Float(total) : 0,
            shadowClip: total > 0 ? Float(shadow) / Float(total) : 0,
            meanLuma: total > 0 ? lumaSum / Float(total) : 0,
            meanR: total > 0 ? rSum / Float(total) : 0,
            meanG: total > 0 ? gSum / Float(total) : 0,
            meanB: total > 0 ? bSum / Float(total) : 0,
            meanSaturation: total > 0 ? satSum / Float(total) : 0,
            skinDeviation: skinDeviation,
            skinRatio: total > 0 ? Float(skinCount) / Float(total) : 0
        )
    }

    // MARK: - 伪彩色 / 斑马纹（叠在画面上的小图）

    /// 伪彩色：按亮度分段上色（近似常见监看屏的配色，不是校准标准）。
    /// 紫=死黑，蓝=暗部，青=暗中，绿=中间调，黄=亮部，橙=接近过曝，红=快溢出，白=已溢出。
    static func falseColorImage(rgb: [UInt8], width: Int, height: Int) -> CGImage? {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            let r = Float(rgb[i * 3])
            let g = Float(rgb[i * 3 + 1])
            let b = Float(rgb[i * 3 + 2])
            let t = (0.299 * r + 0.587 * g + 0.114 * b) / 255
            let c: (UInt8, UInt8, UInt8)
            switch t {
            case ..<0.02: c = (40, 0, 80)       // 死黑：紫
            case ..<0.15: c = (0, 0, 255)       // 暗部：蓝
            case ..<0.35: c = (0, 220, 255)     // 暗中：青
            case ..<0.55: c = (0, 220, 0)       // 中间调：绿
            case ..<0.70: c = (255, 235, 0)     // 亮部：黄
            case ..<0.85: c = (255, 140, 0)     // 接近过曝：橙
            case ..<0.97: c = (255, 0, 0)       // 快溢出：红
            default: c = (255, 255, 255)        // 已溢出：白
            }
            rgba[i * 4] = c.0
            rgba[i * 4 + 1] = c.1
            rgba[i * 4 + 2] = c.2
            rgba[i * 4 + 3] = 255
        }
        return makeImage(rgba: rgba, width: width, height: height)
    }

    /// 斑马纹：亮度 ≥ 235 的像素画斜纹，其他地方透明。
    static func zebraImage(rgb: [UInt8], width: Int, height: Int) -> CGImage? {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                let r = Float(rgb[i * 3])
                let g = Float(rgb[i * 3 + 1])
                let b = Float(rgb[i * 3 + 2])
                let lum = 0.299 * r + 0.587 * g + 0.114 * b
                guard lum >= 235 else { continue }
                let stripe: UInt8 = ((x / 4 + y / 4) % 2 == 0) ? 255 : 0
                rgba[i * 4] = stripe
                rgba[i * 4 + 1] = stripe
                rgba[i * 4 + 2] = stripe
                rgba[i * 4 + 3] = 255
            }
        }
        return makeImage(rgba: rgba, width: width, height: height)
    }

    private static func makeImage(rgba: [UInt8], width: Int, height: Int) -> CGImage? {
        let data = Data(rgba)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width, height: height,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }
}
