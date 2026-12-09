import Foundation

/// 一条建议的严重程度。
enum AdviceLevel {
    /// 严重：很明显的问题，建议马上处理（红色）
    case severe
    /// 注意：有点问题，可以调一下（橙色）
    case notice
    /// 良好：没什么问题（绿色）
    case good

    var label: String {
        switch self {
        case .severe: return "严重"
        case .notice: return "注意"
        case .good: return "良好"
        }
    }

    /// 传给主 App 的级别键（/health 的 adviceLevel 字段；主 App 按它给建议句配圆点颜色）
    var key: String {
        switch self {
        case .severe: return "severe"
        case .notice: return "notice"
        case .good: return "good"
        }
    }
}

/// 一条智能建议：一句话大白话 + 级别。
struct ScopeAdvice {
    let level: AdviceLevel
    let text: String
}

/// 智能建议：纯规则，不联网、不用模型，只看示波器算出来的数字。
/// 阈值都留得比较宽，宁可少报，也不在正常画面上乱报。
/// 最多返回 3 条，最严重的排在最前面；全部正常时只返回一条“都正常”。
/// 建议只是建议，最后以用户的判断为准。
enum ScopeAdvisor {
    static func analyze(data: ScopeData) -> [ScopeAdvice] {
        var list: [ScopeAdvice] = []

        // MARK: - 过曝：高光溢出（亮度 ≥ 250 的像素占比）
        if data.highlightClip > 0.05 {
            list.append(ScopeAdvice(
                level: .severe,
                text: String(format: "高光溢出了 %.1f%%，亮的地方已经死白了，建议降一点曝光", data.highlightClip * 100)
            ))
        } else if data.highlightClip > 0.02 {
            list.append(ScopeAdvice(
                level: .notice,
                text: String(format: "高光有一点溢出（%.1f%%），亮的地方快死白了，曝光可以稍微降一点", data.highlightClip * 100)
            ))
        }

        // MARK: - 过暗 / 死黑
        if data.shadowClip > 0.05 {
            list.append(ScopeAdvice(
                level: .severe,
                text: String(format: "暗的地方糊成一片黑了（死黑 %.1f%%），建议提一点亮度", data.shadowClip * 100)
            ))
        } else if data.shadowClip > 0.02 {
            list.append(ScopeAdvice(
                level: .notice,
                text: String(format: "暗部有一点死黑（%.1f%%），可以稍微提一点亮度", data.shadowClip * 100)
            ))
        }
        // 暗部没死黑，但整体就是暗
        if data.shadowClip <= 0.02 && data.meanLuma < 45 {
            list.append(ScopeAdvice(
                level: .notice,
                text: "画面整体偏暗，建议提一点曝光或补点光"
            ))
        }

        // MARK: - 偏色：平均 R/G/B 差得够大才报
        // 要求主导色同时明显压过另外两个通道，免得把暖黄光错报成偏红。
        let r = data.meanR, g = data.meanG, b = data.meanB
        if r - b > 15 && r - g > 20 {
            list.append(ScopeAdvice(
                level: .notice,
                text: "画面有点发红，红色多了，建议减一点红"
            ))
        } else if b - r > 15 && b - g > 20 {
            list.append(ScopeAdvice(
                level: .notice,
                text: "画面有点偏冷，蓝色多了，建议减一点蓝"
            ))
        } else if g - r > 15 && g - b > 15 {
            list.append(ScopeAdvice(
                level: .notice,
                text: "画面有点发绿，绿色多了，建议减一点绿"
            ))
        } else if r - b > 15 && g - b > 15 {
            // R 和 G 都明显高于 B：暖黄光
            list.append(ScopeAdvice(
                level: .notice,
                text: "画面有点发黄，暖色多了，可以往冷色调一点"
            ))
        }

        // MARK: - 饱和度：平均 (max−min)，0 是全灰，255 是纯色
        if data.meanSaturation > 95 {
            list.append(ScopeAdvice(
                level: .notice,
                text: "颜色太艳了，有点扎眼，可以稍微降一点饱和度"
            ))
        } else if data.meanSaturation < 12 && data.meanLuma > 70 {
            // 太暗的画面饱和度本来就低，不报（暗的问题上面已经报了）
            list.append(ScopeAdvice(
                level: .notice,
                text: "颜色有点灰、太淡了，可以稍微加一点饱和度"
            ))
        }

        // MARK: - 肤色：矢量示波器上肤色均值偏离肤色线
        // skinDeviation 是肤色均值相对肤色线（123°）的角度偏差：
        // 负 = 往红色方向偏，正 = 往黄色方向偏；绝对值够大、肤色像素够多才报。
        if data.skinRatio >= 0.03 && abs(data.skinDeviation) >= 25 {
            if data.skinDeviation < 0 {
                list.append(ScopeAdvice(
                    level: .notice,
                    text: "人脸肤色有点偏红"
                ))
            } else {
                list.append(ScopeAdvice(
                    level: .notice,
                    text: "人脸肤色有点偏黄"
                ))
            }
        }

        // MARK: - 全部正常
        if list.isEmpty {
            return [ScopeAdvice(level: .good, text: "曝光和色彩都正常")]
        }

        // 最严重的在最前面，同级保持上面的顺序，最多 3 条
        let rank: (AdviceLevel) -> Int = { level in
            switch level {
            case .severe: return 0
            case .notice: return 1
            case .good: return 2
            }
        }
        return Array(list.sorted { rank($0.level) < rank($1.level) }.prefix(3))
    }
}
