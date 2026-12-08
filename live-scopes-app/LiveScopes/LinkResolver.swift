import Foundation

/// 链接处理：从分享文本里抠链接、还原短链、取房间号。
/// 抖音部分复用已验证的逻辑；快手和直接地址是新增的。
enum LinkResolver {
    /// 从一段分享文本（可能混着中文、标题、链接）里找出第一个链接。
    /// 也认 rtmp:// 和 rtsp://：播不了也要能抠出来，给一句原因，别让用户猜。
    static func extractFirstURL(from text: String) -> URL? {
        let pattern = #"(?:https?|rtmp|rtsp)://[A-Za-z0-9\-._~:/?#@!$&'()*+,;=%]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            guard let swiftRange = Range(match.range, in: text) else { continue }
            let raw = String(text[swiftRange])
                .trimmingCharacters(in: CharacterSet(charactersIn: "。、，,）)]》"))
            guard let url = URL(string: raw) else { continue }
            return url
        }
        return nil
    }

    /// 还原短链：v.douyin.com / v.kuaishou.com 会 302 跳到长地址，
    /// URLSession 默认跟随跳转，response.url 就是最终地址。
    static func resolveShortLink(_ url: URL, completion: @escaping (URL?) -> Void) {
        var request = URLRequest(url: url)
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        URLSession.shared.dataTask(with: request) { _, response, _ in
            completion(response?.url)
        }.resume()
    }

    // MARK: - 抖音

    /// 从 live.douyin.com/<数字> 取房间号；不是直播间链接返回 nil。
    static func douyinWebRid(from url: URL) -> String? {
        guard url.host?.lowercased() == "live.douyin.com" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let first = parts.first, !first.isEmpty, first.allSatisfy({ $0.isNumber }) else { return nil }
        return first
    }

    static func isDouyinURL(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return host.hasSuffix("douyin.com")
    }

    // MARK: - 快手

    /// 快手直播间长地址是 live.kuaishou.com/u/<作者ID>，
    /// 作者 ID 可能是字母数字组合，不一定是纯数字。
    static func kuaishouAuthorId(from url: URL) -> String? {
        guard url.host?.lowercased() == "live.kuaishou.com" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 2, parts[0] == "u", !parts[1].isEmpty else { return nil }
        return parts[1]
    }

    static func isKuaishouURL(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return host.hasSuffix("kuaishou.com")
    }

    // MARK: - 直接播放地址

    /// 直接粘贴的 HLS 地址（.m3u8）。FLV 地址 iPhone 播不了，单独提示。
    static func isDirectHLSURL(_ url: URL) -> Bool {
        url.path.lowercased().hasSuffix(".m3u8")
    }

    static func isDirectFLVURL(_ url: URL) -> Bool {
        url.path.lowercased().hasSuffix(".flv")
    }

    /// 直接粘贴的 MP4 家族地址（.mp4/.mov/.m4v）：AVPlayer 原生支持，HTTP 渐进式直接播。
    static func isDirectMP4URL(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        return path.hasSuffix(".mp4") || path.hasSuffix(".mov") || path.hasSuffix(".m4v")
    }

    /// 能直接播的格式名：HLS / MP4；播不了的返回 nil（原因见 unsupportedFormatReason）。
    /// 注意：path 不含 ? 后面的查询参数，带签名的地址也能认出来。
    static func directPlayableFormat(for url: URL) -> String? {
        if isDirectHLSURL(url) { return "HLS" }
        if isDirectMP4URL(url) { return "MP4" }
        return nil
    }

    /// iPhone 播不了的格式，一句话原因；能播的、或看不出来的返回 nil。
    static func unsupportedFormatReason(for url: URL) -> String? {
        switch url.scheme?.lowercased() {
        case "rtmp": return "RTMP iPhone 播不了，贴 HLS（.m3u8）地址"
        case "rtsp": return "RTSP iPhone 播不了，贴 HLS（.m3u8）地址"
        default: break
        }
        let path = url.path.lowercased()
        if path.hasSuffix(".flv") { return "FLV iPhone 播不了，贴 HLS（.m3u8）地址" }
        if path.hasSuffix(".mpd") { return "DASH（.mpd）iPhone 播不了，贴 HLS（.m3u8）地址" }
        if path.hasSuffix(".mkv") { return "MKV iPhone 播不了，贴 HLS（.m3u8）或 MP4 地址" }
        if path.hasSuffix(".avi") { return "AVI iPhone 播不了，贴 HLS（.m3u8）或 MP4 地址" }
        if path.hasSuffix(".webm") { return "WebM iPhone 播不了，贴 HLS（.m3u8）或 MP4 地址" }
        return nil
    }
}
