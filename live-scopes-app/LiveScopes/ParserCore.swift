import Foundation
import JavaScriptCore

/// 解析核心：把插件的 douyin-parser.js 跑在 JavaScriptCore 里。
/// 逻辑与「抖音原画地址」插件完全一致（同一份代码抽取），
/// App 只负责把页面数据喂进去、把结果翻译成 Swift 模型。
final class ParserCore {
    private let context: JSContext

    init?() {
        guard let url = Bundle.main.url(forResource: "douyin-parser", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        let ctx = JSContext()
        ctx?.exceptionHandler = { _, exception in
            if let message = exception?.toString() {
                print("[ParserCore] JS 错误：\(message)")
            }
        }
        ctx?.evaluateScript(source)
        guard ctx?.objectForKeyedSubscript("extractDouyinOrigin") != nil else {
            return nil
        }
        self.context = ctx!
    }

    /// paceRaw：WKWebView 里读到的 window.__pace_f 原始数组；
    /// inlineScripts：页面内联脚本里含 __pace_f.push 的脚本全文（备路）。
    func extract(webRid: String, paceRaw: [[Any]], inlineScripts: [String]) -> Result<RoomResult, ExtractError> {
        let input: [String: Any] = [
            "webRid": webRid,
            "paceRaw": paceRaw,
            "inlineScripts": inlineScripts,
        ]
        guard let fn = context.objectForKeyedSubscript("extractDouyinOrigin"),
              let value = fn.call(withArguments: [input]),
              let dict = value.toDictionary() as? [String: Any] else {
            return .failure(.internalError)
        }
        guard dict["ok"] as? Bool == true else {
            let code = dict["code"] as? String ?? "INTERNAL_ERROR"
            return .failure(.from(code: code))
        }
        guard let candidatesRaw = dict["candidates"] as? [[String: Any]] else {
            return .failure(.internalError)
        }
        let candidates: [StreamCandidate] = candidatesRaw.compactMap { item in
            guard let id = item["id"] as? String,
                  let codecRaw = item["codec"] as? String,
                  let url = item["url"] as? String else { return nil }
            let meta = item["metadata"] as? [String: Any] ?? [:]
            return StreamCandidate(
                id: id,
                codec: StreamCandidate.Codec(rawValue: codecRaw) ?? .unknown,
                url: url,
                width: (meta["width"] as? NSNumber)?.intValue,
                height: (meta["height"] as? NSNumber)?.intValue,
                fps: (meta["fps"] as? NSNumber)?.intValue,
                bitrate: (meta["bitrate"] as? NSNumber)?.intValue,
                branch: item["branch"] as? String ?? ""
            )
        }
        guard !candidates.isEmpty else { return .failure(.from(code: "ORIGIN_UNAVAILABLE")) }
        let room = RoomResult(
            anchorName: dict["anchorName"] as? String ?? "直播间 \(webRid)",
            title: dict["title"] as? String ?? "",
            webRid: webRid,
            candidates: candidates,
            selectedId: dict["selectedId"] as? String ?? candidates[0].id,
            capturedAt: Date()
        )
        return .success(room)
    }
}
