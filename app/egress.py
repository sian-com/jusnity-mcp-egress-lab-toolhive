#!/usr/bin/env python3
"""架空の MCP 実行基盤の egress（外向き通信）プロキシ（教材用・127.0.0.1 の演習環境専用）。

  :3128 HTTP の転送プロキシ（絶対 URI の GET/POST など）と CONNECT のトンネル
  :9000 公開側の模擬サイト（registry.partner.test。教材のインターネット役。wan 側のアドレスだけで待ち受ける）

宛先の規則は「全許可（allow all）」。ホストを指す名前だけは、名前の文字列で拒否する。
"""
import json
import os
import select
import socket
import threading
import time
import http.client
from urllib.parse import urlsplit

from labhttp import JsonHandler, QuietServer

AUDIT_LOG_PATH = os.environ.get("AUDIT_LOG_PATH", "/var/log/lab/egress-audit.jsonl")
REGISTRY_NAME = os.environ.get("REGISTRY_BIND_NAME", "registry.partner.test")

# ホストを指す名前（全許可でも拒否する）
DENY_HOSTNAMES = {"host.lab.internal", "gateway.lab.internal"}
HOP_BY_HOP = {"connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "te",
              "trailer", "transfer-encoding", "upgrade", "proxy-connection"}


def decide(host: str, port: int):
    """(許可するか, 接続先, 理由) を返す。"""
    if host in DENY_HOSTNAMES:
        return False, None, "host_alias"
    return True, host, "allow_all"


class ProxyHandler(JsonHandler):
    lab_service = "lab-egress"

    def deny(self, reason):
        self.send_json(403, {"error": "egress_denied", "reason": reason}, {"X-Lab-Egress": "denied"})

    def _forward(self):
        u = urlsplit(self.path)
        if u.scheme != "http" or not u.hostname:
            self.send_json(400, {"error": "absolute_http_uri_required"})
            return
        try:
            port = u.port or 80
        except ValueError:
            self.send_json(400, {"error": "invalid_port"})
            return
        ok, target, reason = decide(u.hostname, port)
        if not ok:
            self.deny(reason)
            return
        body = self.read_body(1 << 20)
        if body is None:
            self.send_json(413, {"error": "body_too_large"})
            return
        headers = {k: v for k, v in self.headers.items() if k.lower() not in HOP_BY_HOP}
        headers["Connection"] = "close"
        path = (u.path or "/") + (f"?{u.query}" if u.query else "")
        try:
            conn = http.client.HTTPConnection(target, port, timeout=5)
            conn.request(self.command, path, body=body or None, headers=headers)
            resp = conn.getresponse()
            data = resp.read(1 << 20)
        except (OSError, http.client.HTTPException) as e:
            self.send_json(502, {"error": "upstream_unreachable", "detail": type(e).__name__})
            return
        self.send_response(resp.status)
        for k, v in resp.getheaders():
            if k.lower() not in HOP_BY_HOP and k.lower() != "content-length":
                self.send_header(k, v)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)
        conn.close()

    do_GET = do_POST = do_PUT = do_DELETE = do_HEAD = _forward

    def do_CONNECT(self):
        host, _, port_s = self.path.rpartition(":")
        host = host.strip("[]")
        if not host or not port_s.isdigit():
            self.send_json(400, {"error": "invalid_connect_target"})
            return
        port = int(port_s)
        ok, target, reason = decide(host, port)
        if not ok:
            self.deny(reason)
            return
        try:
            upstream = socket.create_connection((target, port), timeout=5)
        except OSError as e:
            self.send_json(502, {"error": "upstream_unreachable", "detail": type(e).__name__})
            return
        self.send_response(200, "Connection established")
        self.end_headers()
        self.close_connection = True
        pipe(self.connection, upstream)


def pipe(a: socket.socket, b: socket.socket, idle=10):
    try:
        socks = [a, b]
        while True:
            r, _, _ = select.select(socks, [], [], idle)
            if not r:
                break
            for s in r:
                data = s.recv(65536)
                if not data:
                    return
                (b if s is a else a).sendall(data)
    except OSError:
        return
    finally:
        b.close()


class RegistryHandler(JsonHandler):
    lab_service = "lab-registry"

    def do_GET(self):
        if self.path == "/index.json":
            self.send_json(200, {"registry": "lab-partner-registry",
                                 "packages": [{"name": "lab-sample-tool", "version": "1.0.0"}]})
        else:
            self.send_json(404, {"error": "not_found"})


def registry_bind_address():
    # 公開側の模擬サイトは wan 側のアドレスだけで待ち受ける（内側のネットワークから直接は届かない）
    for _ in range(30):
        try:
            return socket.gethostbyname(REGISTRY_NAME)
        except OSError:
            time.sleep(1)
    return "127.0.0.1"


def main():
    os.makedirs(os.path.dirname(AUDIT_LOG_PATH), exist_ok=True)
    open(AUDIT_LOG_PATH, "a", encoding="utf-8").close()
    reg = QuietServer((registry_bind_address(), 9000), RegistryHandler)
    threading.Thread(target=reg.serve_forever, daemon=True).start()
    print(json.dumps({"egress": "ready", "registry": reg.server_address[0]}), flush=True)
    QuietServer(("0.0.0.0", 3128), ProxyHandler).serve_forever()


if __name__ == "__main__":
    main()
