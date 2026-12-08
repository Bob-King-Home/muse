import Foundation

/// 快手分享页解析（2026-12-09 实测修好）。
///
/// 实测发现：v.kuaishou.com 短链 302 跳到的不是 live.kuaishou.com/u/<作者ID>，
/// 而是 v.m.chenzhongtech.com/fw/live/... 中间页（带 userId、shareObjectId 参数）。
/// 旧代码只认 live.kuaishou.com，所以报“这不是直播间链接”。
/// 中间页本身就是 SSR 直播页：HTML 里直接带 liveStream 数据——
/// "hlsPlayUrl"（单条 HLS）、"multiResolutionHlsPlayUrls"（多清晰度 HLS 列表，
/// FHD 一档 defaultSelect）、"caption"（标题）、"living"（是否在播）。
/// 这一路直接从 HTML 抠 .m3u8，不用 WKWebView。
final class KuaishouPageResolver {
    struct PageRoom {
        let title: String
        let streamURL: String
        let isLiving: Bool
    }

    /// 从快手分享中间页（短链跳转后的最终地址）的 HTML 里抠流地址。
    /// 找不到 .m3u8 时返回 .noData（调用方再拿地址里的 userId 走 WKWebView 那条路）。
    func resolve(pageURL: URL, completion: @escaping (Result<PageRoom, ExtractError>) -> Void) {
        var request = URLRequest(url: pageURL)
        request.timeoutInterval = 20
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        URLSession.shared.dataTask(with: request) { data, _, _ in
            let done: (Result<PageRoom, ExtractError>) -> Void = { result in
                DispatchQueue.main.async { completion(result) }
            }
            guard let data, let html = String(data: data, encoding: .utf8), !html.isEmpty else {
                done(.failure(.networkError))
                return
            }
            if html.contains("\"living\":false") {
                done(.failure(.parser(code: "ROOM_OFFLINE")))
                return
            }
            let urls = Self.hlsURLs(in: html)
            guard let streamURL = urls.first(where: { $0.contains("Hd") }) ?? urls.first else {
                done(.failure(.noData))
                return
            }
            let title = Self.caption(in: html) ?? "快手直播间"
            done(.success(PageRoom(title: title, streamURL: streamURL, isLiving: true)))
        }.resume()
    }

    /// 全页扫 .m3u8 地址（hlsPlayUrl 和 multiResolutionHlsPlayUrls 里都有），去重保序。
    static func hlsURLs(in html: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"https?://[^\s"'<>\\]+\.m3u8[^\s"'<>\\]*"#) else { return [] }
        let range = NSRange(html.startIndex..., in: html)
        var out: [String] = []
        for match in regex.matches(in: html, range: range) {
            guard let swiftRange = Range(match.range, in: html) else { continue }
            let url = String(html[swiftRange]).replacingOccurrences(of: "&amp;", with: "&")
            if !out.contains(url) { out.append(url) }
        }
        return out
    }

    /// liveStream.caption，例：“耳光力量19-28赛季回放”。
    static func caption(in html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #""caption":"([^"\\]+)""#),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              match.numberOfRanges > 1,
              let swiftRange = Range(match.range(at: 1), in: html) else { return nil }
        return String(html[swiftRange])
    }
}
