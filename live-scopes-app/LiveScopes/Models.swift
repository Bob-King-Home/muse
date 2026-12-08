import Foundation

// MARK: - 平台

enum LivePlatform: String, Codable {
    case douyin
    case kuaishou
    case direct

    var label: String {
        switch self {
        case .douyin: return "抖音"
        case .kuaishou: return "快手"
        case .direct: return "直接地址"
        }
    }
}

// MARK: - 流候选（一路播放地址）

struct StreamCandidate: Identifiable, Equatable {
    enum Codec: String, Codable {
        case h265
        case h264
        case unknown
    }

    let id: String
    let codec: Codec
    let url: String
    let width: Int?
    let height: Int?
    let fps: Int?
    let bitrate: Int?
    let branch: String

    var codecLabel: String {
        switch codec {
        case .h265: return "H.265"
        case .h264: return "H.264"
        case .unknown: return "未知编码"
        }
    }

    /// 如：页面标注：1920×1080 · 约 60fps · 约 5.5Mbps
    var paramsText: String {
        var parts: [String] = []
        if let w = width, let h = height { parts.append("\(w)×\(h)") }
        if let f = fps { parts.append("约 \(f)fps") }
        if let b = bitrate { parts.append("约 \(String(format: "%.1f", Double(b) / 1_000_000))Mbps") }
        return parts.isEmpty ? "页面未标注参数" : "页面标注：" + parts.joined(separator: " · ")
    }
}

// MARK: - 解析结果（一个直播间）

struct RoomResult {
    let anchorName: String
    let title: String
    let webRid: String
    let candidates: [StreamCandidate]
    let selectedId: String
    let capturedAt: Date
}

// MARK: - 解析后要播的东西

struct ResolvedStream: Equatable, Hashable {
    let url: String
    let title: String
    let platform: LivePlatform
    /// 抖音是房间号， 快手是作者 ID， 直接地址为空
    let roomId: String
    let codecLabel: String
}

// MARK: - 历史记录（只存输入和标题，不存流地址——地址会过期）

struct HistoryItem: Codable, Identifiable, Equatable {
    var id: String { input }
    let input: String
    let title: String
    let platform: LivePlatform
    let date: Date
}

// MARK: - 错误（大白话文案）

enum ExtractError: LocalizedError {
    case networkError
    case timeout
    case noData
    case internalError
    case notALiveLink
    case flvOnly
    case unsupportedFormat(String)
    case parser(code: String)

    var errorDescription: String? {
        switch self {
        case .networkError: return "打不开直播间页面，检查网络后重试"
        case .timeout: return "打开直播间超时了，重试一次"
        case .noData: return "没读到直播间数据，刷新页面后重试"
        case .internalError: return "解析出了点问题，重试一次"
        case .notALiveLink: return "这不是直播间链接，粘贴抖音/快手直播间链接，或直接粘贴 .m3u8/.mp4 播放地址"
        case .flvOnly: return "这个房间只有 FLV 流，iPhone 播不了，请换个房间或直接粘贴 .m3u8 地址"
        case .unsupportedFormat(let reason): return reason
        case .parser(let code): return Self.message(for: code)
        }
    }

    static func from(code: String) -> ExtractError { .parser(code: code) }

    static func message(for code: String) -> String {
        switch code {
        case "UNSUPPORTED_PAGE": return "请粘贴抖音直播间链接"
        case "ROOM_OFFLINE": return "主播还没开播或已下播"
        case "ROOM_MISMATCH", "ROOM_STATE_UNKNOWN": return "页面数据和房间对不上，重新解析一次"
        case "SCHEMA_UNSUPPORTED": return "平台页面改版了，暂时解析不了，等更新"
        case "DATA_INCOMPLETE", "PAGE_LOADING": return "页面还在加载，稍后再试"
        case "ORIGIN_UNAVAILABLE": return "这个房间没有可用的播放地址"
        case "HLS_UNAVAILABLE": return "这个房间只有 FLV 流，iPhone 播不了"
        case "UNSUPPORTED_STREAM": return "这个房间的流加密或编码不支持"
        case "UNSUPPORTED_CDN": return "这个流的域名暂不支持"
        case "INVALID_MEDIA_URL": return "取到的地址格式不对"
        case "READ_TIMEOUT": return "读取超时了，重试一次"
        default: return "解析失败（\(code)），重试一次"
        }
    }
}
