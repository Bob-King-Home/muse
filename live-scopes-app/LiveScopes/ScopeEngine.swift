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
    /// 清晰度 0...100：拉普拉斯方差取对数映射。参考值（真机未校准）：
    /// >60 清晰、30–60 偏糊、<30 很糊
    let sharpness: Float
    /// 整幅偏色方向 + 程度（程度 = 主导通道均值之差，0...100；0 = 没偏）
    let castDirection: CastDirection
    let castAmount: Float
    /// 人脸：找到最大人脸才算；没找到时 faceFound=false、faceLuma=-1（别硬给数）
    let faceFound: Bool
    let faceLuma: Float
    let faceCastDirection: CastDirection
    let faceCastAmount: Float
}

/// 偏色方向（按平均 R/G/B 的通道差判断，和 ScopeAdvisor 是同一套阈值）。
enum CastDirection: String, Codable {
    case none, yellow, green, red, blue

    var label: String {
        switch self {
        case .none: return "正常"
        case .yellow: return "偏黄"
        case .green: return "偏绿"
        case .red: return "偏红"
        case .blue: return "偏蓝"
        }
    }
}

/// 一帧的实时读数（扩展算好走 /metrics 给主 App；“存一张”时也一起存）。
/// 阈值都是参考值，真机未校准，界面上要标明。
struct FrameMetrics: Codable, Equatable {
    let sequence: Int
    let sharpness: Float        // 0...100
    let highlightClip: Float    // 0...1
    let shadowClip: Float       // 0...1
    let meanLuma: Float         // 0...255
    let castDirection: CastDirection
    let castAmount: Float       // 0...100
    let faceFound: Bool
    let faceLuma: Float         // 0...255，没找到人脸时 -1
    let faceCastDirection: CastDirection
    let faceCastAmount: Float   // 0...100

    init(sequence: Int, data: ScopeData) {
        self.sequence = sequence
        self.sharpness = data.sharpness
        self.highlightClip = data.highlightClip
        self.shadowClip = data.shadowClip
        self.meanLuma = data.meanLuma
        self.castDirection = data.castDirection
        self.castAmount = data.castAmount
        self.faceFound = data.faceFound
        self.faceLuma = data.faceLuma
        self.faceCastDirection = data.faceCastDirection
        self.faceCastAmount = data.faceCastAmount
    }
}

/// 示波器计算：纯 CPU，不用 Metal 也够快。
/// 亮度用 BT.601：Y = 0.299R + 0.587G + 0.114B。
enum ScopeEngine {
    static let waveformColumns = 160
    static let waveformRows = 100
    static let vectorSize = 128

    /// faceRect：Vision 找到的最大人脸，在采样图里的像素坐标（可选，没传就不算人脸）。
    static func compute(rgb: [UInt8], width: Int, height: Int, faceRect: CGRect? = nil) -> ScopeData {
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
        // 亮度图（第二遍算清晰度用）+ 人脸区域累加
        var lumaMap = [Float](repeating: 0, count: total)
        let faceX0 = faceRect.map { max(0, Int($0.minX)) } ?? 0
        let faceX1 = faceRect.map { min(width, Int(ceil($0.maxX))) } ?? 0
        let faceY0 = faceRect.map { max(0, Int($0.minY)) } ?? 0
        let faceY1 = faceRect.map { min(height, Int(ceil($0.maxY))) } ?? 0
        let hasFaceRect = faceRect != nil && faceX1 > faceX0 && faceY1 > faceY0
        var faceLumaSum: Float = 0
        var faceRSum: Float = 0
        var faceGSum: Float = 0
        var faceBSum: Float = 0
        var faceCount = 0

        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 3
                let r = Float(rgb[i])
                let g = Float(rgb[i + 1])
                let b = Float(rgb[i + 2])
                let lum = 0.299 * r + 0.587 * g + 0.114 * b
                lumaMap[y * width + x] = lum
                lumaSum += lum
                rSum += r
                gSum += g
                bSum += b
                satSum += max(r, g, b) - min(r, g, b)
                if hasFaceRect && x >= faceX0 && x < faceX1 && y >= faceY0 && y < faceY1 {
                    faceLumaSum += lum
                    faceRSum += r
                    faceGSum += g
                    faceBSum += b
                    faceCount += 1
                }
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

        // 清晰度：拉普拉斯方差（边缘越锐，方差越大），取对数映射到 0...100。
        // 方差 100 → 100 分，方差 9 → 约 50 分，方差 1 → 约 15 分。
        // 参考映射，真机未校准——阈值只作参考，界面上要标明。
        var lapSum: Float = 0
        var lapSqSum: Float = 0
        var lapCount = 0
        if width >= 3 && height >= 3 {
            for y in 1..<(height - 1) {
                for x in 1..<(width - 1) {
                    let c = lumaMap[y * width + x]
                    let lap = 4 * c - lumaMap[y * width + x - 1] - lumaMap[y * width + x + 1]
                        - lumaMap[(y - 1) * width + x] - lumaMap[(y + 1) * width + x]
                    lapSum += lap
                    lapSqSum += lap * lap
                    lapCount += 1
                }
            }
        }
        let lapMean = lapCount > 0 ? lapSum / Float(lapCount) : 0
        let lapVar = lapCount > 0 ? max(0, lapSqSum / Float(lapCount) - lapMean * lapMean) : 0
        let sharpness = min(100, max(0, 100 * log10(1 + lapVar) / 2.0))

        let meanR = total > 0 ? rSum / Float(total) : 0
        let meanG = total > 0 ? gSum / Float(total) : 0
        let meanB = total > 0 ? bSum / Float(total) : 0
        let (castDirection, castAmount) = Self.cast(r: meanR, g: meanG, b: meanB)

        // 人脸：区域太小（采样图里不到 100 像素）不算，当没找到
        let faceFound = faceCount > 100
        let faceLuma: Float = faceFound ? faceLumaSum / Float(faceCount) : -1
        let (faceCastDirection, faceCastAmount) = faceFound
            ? Self.cast(r: faceRSum / Float(faceCount), g: faceGSum / Float(faceCount), b: faceBSum / Float(faceCount))
            : (.none, 0)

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
            meanR: meanR,
            meanG: meanG,
            meanB: meanB,
            meanSaturation: total > 0 ? satSum / Float(total) : 0,
            skinDeviation: skinDeviation,
            skinRatio: total > 0 ? Float(skinCount) / Float(total) : 0,
            sharpness: sharpness,
            castDirection: castDirection,
            castAmount: castAmount,
            faceFound: faceFound,
            faceLuma: faceLuma,
            faceCastDirection: faceCastDirection,
            faceCastAmount: faceCastAmount
        )
    }

    /// 偏色判断（和 ScopeAdvisor 同一套阈值：通道差够大才报）。
    /// 返回方向 + 程度（程度 = 主导通道差，0...100）。
    static func cast(r: Float, g: Float, b: Float) -> (CastDirection, Float) {
        if r - b > 15 && r - g > 20 { return (.red, min(100, r - g)) }
        if b - r > 15 && b - g > 20 { return (.blue, min(100, b - g)) }
        if g - r > 15 && g - b > 15 { return (.green, min(100, g - b)) }
        if r - b > 15 && g - b > 15 { return (.yellow, min(100, r - b)) }
        return (.none, 0)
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
