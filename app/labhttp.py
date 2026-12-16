"""4つのサービスで共有する、小さな HTTP の補助（教材用）。"""
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class QuietServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True


class JsonHandler(BaseHTTPRequestHandler):
    server_version = "lab-http/0.1"
    sys_version = ""
    # 応答に付ける、どのサービスが答えたかの印（検証スクリプトが使う）
    lab_service = "lab"

    def log_message(self, fmt, *args):  # 標準のアクセスログ（標準エラー）は出さない
        return

    def read_body(self, limit=65536):
        try:
            n = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            n = 0
        if n < 0 or n > limit:
            return None
        return self.rfile.read(n) if n else b""

    def read_json(self):
        raw = self.read_body()
        if raw is None:
            return None, "body_too_large"
        if not raw:
            return {}, None
        try:
            obj = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, ValueError):
            return None, "invalid_json"
        if not isinstance(obj, dict):
            return None, "invalid_json"
        return obj, None

    def send_raw(self, status, body: bytes, content_type="application/json", extra_headers=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("X-Lab-Service", self.lab_service)
        for k, v in (extra_headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def send_json(self, status, obj, extra_headers=None):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_raw(status, body, "application/json; charset=utf-8", extra_headers)


def rpc_result(req_id, result):
    return {"jsonrpc": "2.0", "id": req_id, "result": result}


def rpc_error(req_id, code, message):
    return {"jsonrpc": "2.0", "id": req_id, "error": {"code": code, "message": message}}
