import Foundation

/// 总调度：看用户粘贴的是什么，分流到抖音 / 快手 / 直接地址。
/// 抖音走已验证的 WKWebView + JavaScriptCore 解析核心；
/// 快手走 KuaishouResolver（按公开结构实现，未实测，失败就提示手动粘贴）；
/// 直接 .m3u8 地址不解析，直接播。
enum StreamResolver {
    /// 正在跑的解析器必须有人持有：RoomFetcher / KuaishouResolver 自己是
    /// WKWebView 的 delegate，局部变量一出方法就被释放，回调永远到不了。
    /// 这里静态持有，完成时移除（它们的 finish() 会把 completion 置空，打破循环引用）。
    private static var activeTasks: [AnyObject] = []

    static func resolve(input: String, completion: @escaping (Result<ResolvedStream, ExtractError>) -> Void) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            completion(.failure(.notALiveLink))
            return
        }

        // 整段就是一个地址：直接按地址走
        if let url = URL(string: text), url.scheme != nil {
            resolveURL(url, completion: completion)
            return
        }

        // 从分享文本里抠链接
        guard let url = LinkResolver.extractFirstURL(from: text) else {
            completion(.failure(.notALiveLink))
            return
        }
        resolveURL(url, completion: completion)
    }

    /// 一个 URL 的分流。顺序有讲究：先认能直接播的地址（.m3u8/.mp4），
    /// 再认抖音/快手直播间——因为 CDN 上的直连地址 host 也可能是 douyin.com，
    /// 先按直播间走会把它当房间号解析，直接判死。
    private static func resolveURL(_ url: URL, completion: @escaping (Result<ResolvedStream, ExtractError>) -> Void) {
        // 1) 能直接播：.m3u8（HLS）、.mp4/.mov/.m4v，不解析直接播，并标出格式名
        if let format = LinkResolver.directPlayableFormat(for: url) {
            completion(.success(ResolvedStream(
                url: url.absoluteString, title: "直接播放地址", platform: .direct, roomId: "", codecLabel: format
            )))
            return
        }
        // 2) 播不了的格式：一句话说清原因和该贴什么（放直播间判断前面，
        // 直连的坏格式地址 host 也可能是平台域名，别让它先走进解析器）
        if let reason = LinkResolver.unsupportedFormatReason(for: url) {
            completion(.failure(.unsupportedFormat(reason)))
            return
        }
        // 3) 抖音 / 快手直播间链接：走各自的解析器
        if LinkResolver.isDouyinURL(url) {
            resolveDouyin(url: url, completion: completion)
        } else if LinkResolver.isKuaishouURL(url) {
            resolveKuaishou(url: url, completion: completion)
        } else {
            completion(.failure(.notALiveLink))
        }
    }

    // MARK: - 抖音（已验证的路线）

    private static func resolveDouyin(url: URL, completion: @escaping (Result<ResolvedStream, ExtractError>) -> Void) {
        // 短链先还原成长链
        let work: (URL) -> Void = { finalURL in
            guard let webRid = LinkResolver.douyinWebRid(from: finalURL) else {
                completion(.failure(.notALiveLink))
                return
            }
            let fetcher = RoomFetcher()
            activeTasks.append(fetcher)
            fetcher.fetch(webRid: webRid) { result in
                activeTasks.removeAll { $0 === fetcher }
                switch result {
                case .failure(let error):
                    completion(.failure(error))
                case .success(let output):
                    guard let core = ParserCore() else {
                        completion(.failure(.internalError))
                        return
                    }
                    switch core.extract(webRid: output.webRid, paceRaw: output.paceRaw, inlineScripts: output.inlineScripts) {
                    case .failure(let error):
                        completion(.failure(error))
                    case .success(let room):
                        // 示波器要逐帧解码，优先取 H.264（兼容性最好）；没有再退到其他编码
                        let picked = room.candidates.first(where: { $0.codec == .h264 })
                            ?? room.candidates.first(where: { $0.id == room.selectedId })
                            ?? room.candidates.first
                        guard let candidate = picked else {
                            completion(.failure(.parser(code: "ORIGIN_UNAVAILABLE")))
                            return
                        }
                        completion(.success(ResolvedStream(
                            url: candidate.url,
                            title: room.title.isEmpty ? room.anchorName : "\(room.anchorName) · \(room.title)",
                            platform: .douyin,
                            roomId: webRid,
                            codecLabel: candidate.codecLabel
                        )))
                    }
                }
            }
        }
        if url.host?.lowercased() == "v.douyin.com" {
            LinkResolver.resolveShortLink(url) { finalURL in
                guard let finalURL else {
                    completion(.failure(.networkError))
                    return
                }
                work(finalURL)
            }
        } else {
            work(url)
        }
    }

    // MARK: - 快手

    private static func resolveKuaishou(url: URL, completion: @escaping (Result<ResolvedStream, ExtractError>) -> Void) {
        let work: (URL) -> Void = { finalURL in
            // 长地址 live.kuaishou.com/u/<作者ID>：走 WKWebView 那条老路
            if let authorId = LinkResolver.kuaishouAuthorId(from: finalURL) {
                let resolver = KuaishouResolver()
                activeTasks.append(resolver)
                resolver.resolve(authorId: authorId) { result in
                    activeTasks.removeAll { $0 === resolver }
                    switch result {
                    case .failure(let error):
                        completion(.failure(error))
                    case .success(let room):
                        completion(.success(ResolvedStream(
                            url: room.streamURL,
                            title: room.title.isEmpty ? room.authorName : "\(room.authorName) · \(room.title)",
                            platform: .kuaishou,
                            roomId: authorId,
                            codecLabel: room.format
                        )))
                    }
                }
                return
            }
            // 短链跳到的中间页（v.m.chenzhongtech.com/...）：直接从页面 HTML 抠 .m3u8
            let pageResolver = KuaishouPageResolver()
            activeTasks.append(pageResolver)
            pageResolver.resolve(pageURL: finalURL) { result in
                activeTasks.removeAll { $0 === pageResolver }
                switch result {
                case .success(let room):
                    completion(.success(ResolvedStream(
                        url: room.streamURL,
                        title: room.title,
                        platform: .kuaishou,
                        roomId: userId(from: finalURL) ?? "",
                        codecLabel: "HLS"
                    )))
                case .failure(.noData):
                    // 页面里没抠到流：地址里有 userId 就回退到 WKWebView 那条路
                    if let authorId = userId(from: finalURL) {
                        let resolver = KuaishouResolver()
                        activeTasks.append(resolver)
                        resolver.resolve(authorId: authorId) { result in
                            activeTasks.removeAll { $0 === resolver }
                            switch result {
                            case .failure(let error):
                                completion(.failure(error))
                            case .success(let room):
                                completion(.success(ResolvedStream(
                                    url: room.streamURL,
                                    title: room.title.isEmpty ? room.authorName : "\(room.authorName) · \(room.title)",
                                    platform: .kuaishou,
                                    roomId: authorId,
                                    codecLabel: room.format
                                )))
                            }
                        }
                    } else {
                        completion(.failure(.noData))
                    }
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
        if url.host?.lowercased() == "v.kuaishou.com" {
            LinkResolver.resolveShortLink(url) { finalURL in
                guard let finalURL else {
                    completion(.failure(.networkError))
                    return
                }
                work(finalURL)
            }
        } else {
            work(url)
        }
    }

    /// 中间页地址里的 userId 参数（快手作者 ID），用来回退到 WKWebView 解析。
    private static func userId(from url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "userId" })?.value
    }
}
