#!/usr/bin/env python3
"""模拟器验证用的本机回环测试服务：模拟广播扩展的 HTTP 服务。
127.0.0.1:19876，接口和真扩展一模一样：
- GET /frame.jpg：测试示波器图（test-frame.jpg，720×540 新样式），每取一次序号 +1，模拟在出帧
- GET /health：{"alive": true, "frames": N, "lastFrameAt": 时间戳,
  "advice": 建议句, "adviceLevel": "severe"}（建议句走 /health，不 baked 进图里）
- GET /selection：回当前选择（测试服务固定返回组合+亮度波形）
只跑在云端验证的 runner 上，不进 App。
"""
import json
import os
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
FRAME_PATH = os.path.join(HERE, "test-frame.jpg")
with open(FRAME_PATH, "rb") as f:
    FRAME_JPEG = f.read()

counter = [0]


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def _send(self, status, content_type, body, extra=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        if extra:
            for key, value in extra.items():
                self.send_header(key, value)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        if body:
            self.wfile.write(body)

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path == "/frame.jpg":
            counter[0] += 1
            self._send(200, "image/jpeg", FRAME_JPEG,
                       {"X-Frame-Sequence": str(counter[0])})
        elif path == "/health":
            body = json.dumps({"alive": True, "frames": counter[0],
                               "samples": counter[0] * 6,
                               "videoSamples": counter[0] * 6,
                               "lastFrameAt": int(time.time()),
                               "lastError": "",
                               "advice": "暗的地方糊成一片黑了（死黑 22.2%），建议提一点亮度",
                               "adviceLevel": "severe"},
                              ensure_ascii=False).encode()
            self._send(200, "application/json", body)
        elif path == "/selection":
            self._send(200, "application/json",
                       b'{"kind":"combo","mode":"luma"}')
        else:
            self._send(404, "text/plain", b"not found")


if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", 19876), Handler)
    server.daemon_threads = True
    print("loopback test server on 127.0.0.1:19876", flush=True)
    server.serve_forever()
