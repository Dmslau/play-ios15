#!/usr/bin/env python3
# 局域网日志接收服务（运行在 Windows 电脑上）
# 用法：python scripts/log_server.py [--port 8080] [--host 0.0.0.0]
# iOS 端配置：Logger.shared.remoteUploadURL = "http://<电脑局域网IP>:8080/logs"
#           Logger.shared.isRemoteUploadEnabled = true

import argparse
import json
import os
from datetime import datetime
from http.server import HTTPServer, BaseHTTPRequestHandler

LOG_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "received_logs")
os.makedirs(LOG_DIR, exist_ok=True)


class LogHandler(BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path != "/logs":
            self.send_response(404)
            self.end_headers()
            return

        content_length = int(self.headers.get("Content-Length", 0))
        body = self.rfile.read(content_length)

        try:
            data = json.loads(body)
        except json.JSONDecodeError:
            self.send_response(400)
            self.end_headers()
            return

        device = data.get("device", "unknown")
        os_info = data.get("os", "unknown")
        logs = data.get("logs", [])

        safe_device = "".join(c for c in device if c.isalnum() or c in ("-", "_")) or "unknown"
        log_path = os.path.join(LOG_DIR, safe_device + ".log")

        lines = []
        now = datetime.now().isoformat()
        for entry in logs:
            ts = entry.get("timestamp", now)
            level = entry.get("level", "INFO")
            msg = entry.get("message", "")
            file = entry.get("file", "")
            line = entry.get("line", 0)
            func = entry.get("function", "")
            lines.append("[" + now + "] [RECEIVED] " + ts + " [" + level + "] " + file + ":" + str(line) + " " + func + " - " + msg)

        with open(log_path, "a", encoding="utf-8") as f:
            f.write("=== Device: " + device + " | OS: " + os_info + " | " + now + " ===\n")
            f.write("\n".join(lines))
            f.write("\n\n")

        print("[" + now + "] Received " + str(len(logs)) + " log(s) from " + device)

        self.send_response(200)
        self.end_headers()

    def log_message(self, format, *args):
        pass


def main():
    parser = argparse.ArgumentParser(description="Coda 局域网日志接收服务")
    parser.add_argument("--host", default="0.0.0.0", help="监听地址（默认 0.0.0.0）")
    parser.add_argument("--port", type=int, default=8080, help="监听端口（默认 8080）")
    args = parser.parse_args()

    server = HTTPServer((args.host, args.port), LogHandler)
    print("Coda 日志接收服务运行在 http://" + args.host + ":" + str(args.port))
    print("日志保存目录: " + LOG_DIR)
    print("iOS 端配置: Logger.shared.remoteUploadURL = \"http://<电脑IP>:" + str(args.port) + "/logs\"")
    print("按 Ctrl+C 停止服务\n")

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\n服务已停止")
        server.server_close()


if __name__ == "__main__":
    main()
