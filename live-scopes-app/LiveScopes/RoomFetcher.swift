import Foundation
import WebKit

/// 取房间数据：用 WKWebView 加载直播间页面（真实浏览器环境，有 Cookie、能跑 JS），
/// 读出 window.__pace_f；读不到时退到扫内联脚本。与插件的 capture 逻辑对应，
/// 只是插件走 chrome.scripting 注入，App 直接在自己的 WKWebView 里读。
final class RoomFetcher: NSObject, WKNavigationDelegate {
    struct FetchOutput {
        let webRid: String
        let paceRaw: [[Any]]
        let inlineScripts: [String]
    }

    private var webView: WKWebView?
    private var webRid = ""
    private var completion: ((Result<FetchOutput, ExtractError>) -> Void)?
    private var timeoutWork: DispatchWorkItem?
    private var finished = false

    func fetch(webRid: String, completion: @escaping (Result<FetchOutput, ExtractError>) -> Void) {
        self.webRid = webRid
        self.completion = completion
        self.finished = false

        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        self.webView = webView

        guard let url = URL(string: "https://live.douyin.com/\(webRid)") else {
            finish(.failure(.internalError))
            return
        }
        var request = URLRequest(url: url)
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        webView.load(request)

        let work = DispatchWorkItem { [weak self] in self?.finish(.failure(.timeout)) }
        timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // 页面加载完后再等一会儿，让 Flight 数据流完
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            self?.readPace()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(.networkError))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(.networkError))
    }

    // MARK: 读取数据

    private func readPace() {
        guard let webView else { return }
        Task { [weak self] in
            guard let self else { return }
            if let json = try? await webView.evaluateJavaScript("JSON.stringify(window.__pace_f || [])") as? String,
               let data = json.data(using: .utf8),
               let raw = try? JSONSerialization.jsonObject(with: data) as? [[Any]],
               !raw.isEmpty {
                self.finish(.success(FetchOutput(webRid: self.webRid, paceRaw: raw, inlineScripts: [])))
            } else {
                await self.readInlineScripts()
            }
        }
    }

    private func readInlineScripts() async {
        guard let webView else { return }
        let js = """
        JSON.stringify(Array.from(document.scripts)
          .filter(s => !s.src && s.textContent.includes('__pace_f.push'))
          .map(s => s.textContent))
        """
        if let json = try? await webView.evaluateJavaScript(js) as? String,
           let data = json.data(using: .utf8),
           let scripts = try? JSONSerialization.jsonObject(with: data) as? [String],
           !scripts.isEmpty {
            finish(.success(FetchOutput(webRid: webRid, paceRaw: [], inlineScripts: scripts)))
        } else {
            finish(.failure(.noData))
        }
    }

    private func finish(_ result: Result<FetchOutput, ExtractError>) {
        guard !finished else { return }
        finished = true
        timeoutWork?.cancel()
        timeoutWork = nil
        let completion = self.completion
        self.completion = nil
        self.webView = nil
        DispatchQueue.main.async { completion?(result) }
    }
}
