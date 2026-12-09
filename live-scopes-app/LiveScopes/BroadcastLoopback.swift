import Darwin
import Foundation
import UIKit

/// 本机回环 HTTP 通道：广播扩展和主 App 之间传示波器画面的路。
/// 背景：App Groups 共享容器在 SideStore 重签后被去掉（v2.0 已证实），
/// 剪贴板通道在用户真机上也不好用（v2.1 用户反馈，需求就是捕捉手机屏幕画面）。
/// 所以改成本机回环：扩展在 127.0.0.1 起一个极简 HTTP 服务，
/// 主 App 用 HTTP 取帧。回环地址不走外网、不触发本地网络权限弹窗，
/// 不需要任何 entitlement，免费证书也能用。
///
/// 三个接口（v2.4 加第四个）：
/// - GET /frame.jpg：最新一帧示波器 JPEG（720×540，质量 0.85），
///   响应头 X-Frame-Sequence 是帧序号；还没出帧时回 204。
/// - GET /health：{"alive":true,"frames":已出帧数,"lastFrameAt":上次出帧时间戳,
///   "advice":最新一条建议,"adviceLevel":"severe"|"notice"|"good"}，
///   主 App 靠它判断扩展本身活没活、拿建议句显示在预览图下方。
/// - GET /metrics：最新一帧的实时读数 JSON（清晰度/人脸/偏色/溢出，
///   见 FrameMetrics），主 App 每 0.2 秒随帧一起取；还没算出时回 204。
/// - GET /selection?kind=readings：主 App 告诉扩展用户选了哪档显示
///   （容器打不开时共享 UserDefaults 各进程不通，选择只能走这条路）。
///
/// 扩展和主 App 是两个进程，互相调不到方法：扩展用 LoopbackFrameServer，
/// 主 App 用 LoopbackFrameClient。两个类都在这个文件里，两个 target 共用。
enum BroadcastLoopback {
    /// 依次试这几个端口：首选 19876，被占了就往后顺延
    static let ports = [19876, 19877, 19878, 19879]
    /// 画面宽度：720（渲染画布 720×540，4:3，和预览面板比例一致）
    static let frameWidth: CGFloat = 720
    static let frameHeight: CGFloat = 540
    /// JPEG 质量：0.85——720×540 一张约 60–120KB（示波器图大面积纯黑，压得住），
    /// 5fps 走本机回环没压力；旧的 360×270、0.6 在小窗里糊得看不清，已弃用。
    static let jpegQuality: CGFloat = 0.85

    /// 示波器 CGImage 缩到 720×540、压成 JPEG（扩展每帧调一次）。
    static func jpegData(from cgImage: CGImage) -> Data? {
        let size = CGSize(width: frameWidth, height: frameHeight)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: cgImage).draw(in: CGRect(origin: .zero, size: size))
        }
        return image.jpegData(compressionQuality: jpegQuality)
    }
}

/// 扩展里的极简 HTTP 服务（BSD socket，不用任何三方库，不用 entitlement）。
/// 内存很省：一次只处理一个连接，读最多 2KB 请求头，回包就关。
/// 任何一步失败都只跳过，不抛异常、不崩扩展。
final class LoopbackFrameServer {
    static let shared = LoopbackFrameServer()

    private let lock = NSLock()
    private var latestJPEG: Data?
    private var latestSequence = 0
    private var frameCount = 0
    private var lastFrameAt: TimeInterval = 0
    /// 最新一条建议句 + 级别（扩展每帧算好后一起存下，/health 带给主 App；
    /// 建议句不再 baked 进 JPEG，主 App 显示在预览图下方的正常文字里）。
    private var latestAdvice = ""
    private var latestAdviceLevel = ""
    /// 最新一帧的实时读数（扩展每帧算好后一起存下，走 /metrics 给主 App）
    private var latestMetrics: FrameMetrics?
    private var selectionKind = FloatingScopeKind.readings
    /// 扩展出帧定位（真机上一次就能定位，不用再猜）：
    /// 收到多少个画面样本 / 其中多少个是视频帧 / 最近一次算帧失败的原因。
    /// 样本数是 0 = 系统根本没给扩展送画面；视频帧 >0 但出帧数是 0 = 算帧被拦住了。
    private var sampleCount = 0
    private var videoSampleCount = 0
    private var lastError = ""

    private var listenFD: Int32 = -1
    private var running = false
    private(set) var port = 0
    private let queue = DispatchQueue(label: "livescopes.loopback", qos: .utility)

    /// 起服务：依次试 19876→19879，绑上就返回端口，都被占返回 nil。
    /// 广播开始时调一次；重复调直接返回已绑的端口。
    func start() -> Int? {
        lock.lock()
        if running, port != 0 {
            let bound = port
            lock.unlock()
            return bound
        }
        lock.unlock()
        // 写半开连接直接断，别让 SIGPIPE 把扩展进程杀掉
        signal(SIGPIPE, SIG_IGN)
        for candidate in BroadcastLoopback.ports {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { continue }
            var reuse: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = UInt16(candidate).bigEndian
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0, listen(fd, 4) == 0 else {
                close(fd)
                continue
            }
            // 非阻塞 accept：停服务时不用等，轮询到 running=false 就退出
            let flags = fcntl(fd, F_GETFL, 0)
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            lock.lock()
            listenFD = fd
            running = true
            port = candidate
            lock.unlock()
            queue.async { [weak self] in self?.acceptLoop() }
            return candidate
        }
        return nil
    }

    /// 停服务（广播结束时调；进程被系统回收时也不用调，死了就没了）。
    func stop() {
        lock.lock()
        running = false
        let fd = listenFD
        listenFD = -1
        port = 0
        lock.unlock()
        if fd >= 0 { close(fd) }
    }

    /// 扩展每算出一帧调一次：存下 JPEG 和当时的建议句、实时读数，等主 App 来取。
    func updateFrame(jpeg: Data, sequence: Int, advice: String = "", adviceLevel: String = "", metrics: FrameMetrics? = nil) {
        lock.lock()
        latestJPEG = jpeg
        latestSequence = sequence
        frameCount += 1
        lastFrameAt = Date().timeIntervalSince1970
        lastError = ""
        latestAdvice = advice
        latestAdviceLevel = adviceLevel
        if let metrics { latestMetrics = metrics }
        lock.unlock()
    }

    /// 系统每送一个画面样本调一次（processSampleBuffer 开头调，节流之前调，
    /// 这样就算被节流拦了也能数到）。
    func noteSample(video: Bool) {
        lock.lock()
        sampleCount += 1
        if video { videoSampleCount += 1 }
        lock.unlock()
    }

    /// 算帧在某一步失败时记一句原因（大白话，状态卡直接显示）。
    func noteError(_ reason: String) {
        lock.lock()
        lastError = reason
        lock.unlock()
    }

    /// 当前用户选的显示档位（主 App 通过 /selection 推过来）。
    func currentSelection() -> FloatingScopeKind {
        lock.lock()
        defer { lock.unlock() }
        return selectionKind
    }

    // MARK: - accept 循环

    private func acceptLoop() {
        while true {
            lock.lock()
            let alive = running
            let fd = listenFD
            lock.unlock()
            guard alive, fd >= 0 else { return }
            let client = accept(fd, nil, nil)
            if client >= 0 {
                handleConnection(client)
            } else {
                // 没连接就歇 50ms 再看，别空转烧电
                usleep(50_000)
            }
        }
    }

    private func handleConnection(_ fd: Int32) {
        defer { close(fd) }
        // 读超时 2 秒：半开连接别卡住循环
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var noPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noPipe, socklen_t(MemoryLayout<Int32>.size))
        var buffer = [UInt8](repeating: 0, count: 2048)
        let count = recv(fd, &buffer, buffer.count, 0)
        guard count > 0,
              let request = String(bytes: buffer[0..<count], encoding: .utf8),
              let firstLine = request.components(separatedBy: "\r\n").first else { return }
        let parts = firstLine.components(separatedBy: " ")
        guard parts.count >= 2, parts[0] == "GET" else {
            sendAll(fd, data: httpResponse(status: "405 Method Not Allowed", contentType: "text/plain", body: Data()))
            return
        }
        let target = parts[1]
        let path = target.components(separatedBy: "?").first ?? target
        let query = target.contains("?") ? String(target.split(separator: "?", maxSplits: 1).last ?? "") : ""
        switch path {
        case "/frame.jpg":
            sendFrame(fd)
        case "/health":
            sendHealth(fd)
        case "/metrics":
            sendMetrics(fd)
        case "/selection":
            sendSelection(fd, query: query)
        default:
            sendAll(fd, data: httpResponse(status: "404 Not Found", contentType: "text/plain", body: Data()))
        }
    }

    // MARK: - 四个接口

    private func sendFrame(_ fd: Int32) {
        lock.lock()
        let jpeg = latestJPEG
        let sequence = latestSequence
        lock.unlock()
        guard let jpeg else {
            // 扩展活着但还没出第一帧：204，主 App 继续等
            sendAll(fd, data: Data("HTTP/1.1 204 No Content\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
            return
        }
        var header = "HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\n"
        header += "X-Frame-Sequence: \(sequence)\r\n"
        header += "Content-Length: \(jpeg.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(jpeg)
        sendAll(fd, data: response)
    }

    private func sendHealth(_ fd: Int32) {
        lock.lock()
        let frames = frameCount
        let samples = sampleCount
        let videoSamples = videoSampleCount
        let last = lastFrameAt
        let error = lastError
        let advice = latestAdvice
        let adviceLevel = latestAdviceLevel
        lock.unlock()
        // /health 要能区分三种状态：连不上 = 扩展没响应；
        // 连得上、出帧数是 0 = 扩展活着但没出帧（看 samples/lastError 定位）；
        // 出帧数在涨 = 正常出帧。建议句也顺带给主 App，显示在预览图下方。
        let dict: [String: Any] = [
            "alive": true,
            "frames": frames,
            "samples": samples,
            "videoSamples": videoSamples,
            "lastFrameAt": Int(last),
            "lastError": error,
            "advice": advice,
            "adviceLevel": adviceLevel,
        ]
        let body = (try? JSONSerialization.data(withJSONObject: dict)) ?? Data("{\"alive\":true}".utf8)
        sendAll(fd, data: httpResponse(status: "200 OK", contentType: "application/json", body: body))
    }

    private func sendMetrics(_ fd: Int32) {
        lock.lock()
        let metrics = latestMetrics
        lock.unlock()
        guard let metrics,
              let body = try? JSONEncoder().encode(metrics) else {
            // 还没算出第一帧读数：204，主 App 继续等
            sendAll(fd, data: Data("HTTP/1.1 204 No Content\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
            return
        }
        sendAll(fd, data: httpResponse(status: "200 OK", contentType: "application/json", body: body))
    }

    private func sendSelection(_ fd: Int32, query: String) {
        if !query.isEmpty,
           let components = URLComponents(string: "/selection?" + query),
           let items = components.queryItems {
            var kind = selectionKind
            for item in items {
                if item.name == "kind", let raw = item.value, let value = FloatingScopeKind(rawValue: raw) {
                    kind = value
                }
            }
            lock.lock()
            selectionKind = kind
            lock.unlock()
        }
        lock.lock()
        let kind = selectionKind
        lock.unlock()
        let json = "{\"kind\":\"\(kind.rawValue)\"}"
        sendAll(fd, data: httpResponse(status: "200 OK", contentType: "application/json", body: Data(json.utf8)))
    }

    // MARK: - 小工具

    private func httpResponse(status: String, contentType: String, body: Data) -> Data {
        var header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        return response
    }

    private func sendAll(_ fd: Int32, data: Data) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let count = send(fd, base.advanced(by: sent), data.count - sent, 0)
                if count <= 0 { return }
                sent += count
            }
        }
    }
}

/// 主 App 用的回环客户端：URLSession 取帧，不用任何三方库。
/// 回环地址不受 ATS 限制、不弹本地网络权限，免费证书也能用。
/// 所有方法都带 1 秒超时，失败返回失败，不抛异常。
enum LoopbackFrameClient {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.0
        config.timeoutIntervalForResource = 1.0
        config.waitsForConnectivity = false
        // 回环流量绝不走代理：云端验证机的代理会把 127.0.0.1 也送去代理导致连不上。
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config)
    }()

    enum FrameFetch {
        case frame(Data, Int) // JPEG、序号
        case noFrame          // 扩展活着，但还没出第一帧（204）
        case failed           // 连不上 / 超时 / 坏响应
    }

    /// /health 回来的扩展状态：出帧数、样本数、最近失败原因、最新一条建议句。
    /// 出帧数是 0 但样本数 >0 = 扩展活着、系统在送画面，但算帧被拦住了；
    /// 样本数也是 0 = 系统根本没给扩展送画面。
    struct Health {
        let frames: Int
        let samples: Int
        let videoSamples: Int
        let lastFrameAt: TimeInterval
        let lastError: String
        let advice: String
        let adviceLevel: String
    }

    /// 依次试 19876→19879，哪个端口的 /health 通就走哪个，连同健康状态一起返回。
    static func probe() async -> (port: Int, health: Health)? {
        for port in BroadcastLoopback.ports {
            if let health = await fetchHealth(port: port) {
                return (port, health)
            }
        }
        return nil
    }

    /// /health 通不通（只判断扩展活没活，顺带拿出帧定位信息）。
    static func fetchHealth(port: Int) async -> Health? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else { return nil }
        do {
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (json["alive"] as? NSNumber)?.boolValue == true else { return nil }
            return Health(
                frames: (json["frames"] as? NSNumber)?.intValue ?? 0,
                samples: (json["samples"] as? NSNumber)?.intValue ?? 0,
                videoSamples: (json["videoSamples"] as? NSNumber)?.intValue ?? 0,
                lastFrameAt: (json["lastFrameAt"] as? NSNumber)?.doubleValue ?? 0,
                lastError: json["lastError"] as? String ?? "",
                advice: json["advice"] as? String ?? "",
                adviceLevel: json["adviceLevel"] as? String ?? ""
            )
        } catch {
            return nil
        }
    }

    /// 取最新一帧（约 0.2 秒调一次）。
    static func fetchFrame(port: Int) async -> FrameFetch {
        guard let url = URL(string: "http://127.0.0.1:\(port)/frame.jpg") else { return .failed }
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse else { return .failed }
            switch http.statusCode {
            case 200:
                guard !data.isEmpty,
                      let sequence = sequence(from: http) else { return .failed }
                return .frame(data, sequence)
            case 204:
                return .noFrame
            default:
                return .failed
            }
        } catch {
            return .failed
        }
    }

    /// 取最新一帧的实时读数（约 0.2 秒调一次，和取帧一起）。
    /// 还没算出读数回 204 → nil；连不上/坏响应 → nil。
    static func fetchMetrics(port: Int) async -> FrameMetrics? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/metrics") else { return nil }
        do {
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  !data.isEmpty else { return nil }
            return try? JSONDecoder().decode(FrameMetrics.self, from: data)
        } catch {
            return nil
        }
    }

    /// 用户改了显示档位就推一次（发完不管，失败下次探测到端口时再推）。
    static func pushSelection(port: Int, kind: FloatingScopeKind) {
        guard let url = URL(string: "http://127.0.0.1:\(port)/selection?kind=\(kind.rawValue)") else { return }
        session.dataTask(with: url).resume()
    }

    private static func sequence(from response: HTTPURLResponse) -> Int? {
        for (key, value) in response.allHeaderFields {
            guard let keyString = key as? String,
                  keyString.lowercased() == "x-frame-sequence",
                  let valueString = value as? String,
                  let sequence = Int(valueString) else { continue }
            return sequence
        }
        return nil
    }
}
