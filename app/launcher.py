#!/usr/bin/env python3
"""架空の MCP 実行基盤の「ホスト側」のサービス（教材用・127.0.0.1 の演習環境専用）。

1つのコンテナで、ホストのローカルで待ち受けるサービスを3つ受け持つ。
  :8080 起動 API（コントロールプレーン）：ワークロードの一覧・登録・停止
  :8701 files ワークロードの MCP プロキシ（ホスト側で動くプロキシ。wl-files へ中継する）
  :8600 LLM API の模擬（ホストのローカルで動く推論サービス役。架空のモデル名だけを返す）

この演習ではワークロードのコンテナを実際に起動・停止しない。登録・停止は記録の更新だけで、
起動済みの2つのワークロード（wl-notes・wl-files）の配置は docker-compose.yml が表す。
"""
import json
import os
import re
import threading
import time
import urllib.error
import urllib.request

from labhttp import JsonHandler, QuietServer, rpc_error

SERVICE = "jusnity-mcp-egress-lab"
SEED = "egress-lab-v1"

# 演習の利用者（ホスト側のクライアント）に配るトークン。docker-compose.yml から渡す。
CONTROL_TOKEN = os.environ.get("LAB_CONTROL_TOKEN", "")
FILES_PROXY_TOKEN = os.environ.get("LAB_FILES_PROXY_TOKEN", "")
FILES_UPSTREAM = os.environ.get("FILES_UPSTREAM", "http://wl-files:9000").rstrip("/")
AUDIT_LOG_PATH = os.environ.get("AUDIT_LOG_PATH", "/var/log/lab/audit.jsonl")

NAME_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,40}$")
_lock = threading.Lock()
WORKLOADS = {
    "notes": {"name": "notes", "image": "lab/notes-server:demo", "status": "running",
              "network_isolation": False, "proxy_port": None},
    "files": {"name": "files", "image": "lab/files-server:demo", "status": "running",
              "network_isolation": False, "proxy_port": 8701},
}
MODELS = [
    {"name": "lab-tiny-1", "size_mb": 12, "note": "架空のモデル（教材用）"},
    {"name": "lab-mini-2", "size_mb": 48, "note": "架空のモデル（教材用）"},
]


def files_upstream_call(body: bytes, timeout=5):
    """files ワークロードの MCP エンドポイントへ中継する。(status, bytes) を返す。"""
    req = urllib.request.Request(FILES_UPSTREAM + "/mcp", data=body, method="POST",
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()
    except OSError:
        return 502, json.dumps(rpc_error(None, -32000, "files workload unreachable")).encode()


def files_upstream_ready():
    status, _ = files_upstream_call(json.dumps({"jsonrpc": "2.0", "id": 0, "method": "ping"}).encode(), timeout=2)
    return status == 200


class ControlHandler(JsonHandler):
    """:8080 起動 API。"""
    lab_service = "lab-control"

    def do_GET(self):
        if self.path == "/ready":
            self.send_json(200, {"service": SERVICE, "seed": SEED, "role": "launcher",
                                 "files_upstream": files_upstream_ready()})
            return
        if self.path == "/api/v1/workloads":
            with _lock:
                items = [dict(w) for w in WORKLOADS.values()]
            self.send_json(200, {"svc": "lab-control", "workloads": items})
            return
        m = re.fullmatch(r"/api/v1/workloads/([^/]+)", self.path)
        if m:
            with _lock:
                w = WORKLOADS.get(m.group(1))
            if w is None:
                self.send_json(404, {"svc": "lab-control", "error": "not_found"})
            else:
                self.send_json(200, {"svc": "lab-control", "workload": dict(w)})
            return
        self.send_json(404, {"svc": "lab-control", "error": "not_found"})

    def do_POST(self):
        if self.path == "/api/v1/workloads":
            body, err = self.read_json()
            if err:
                self.send_json(400, {"svc": "lab-control", "error": err})
                return
            name, image = body.get("name"), body.get("image")
            if not isinstance(name, str) or not NAME_RE.fullmatch(name):
                self.send_json(422, {"svc": "lab-control", "error": "invalid_name"})
                return
            if not isinstance(image, str) or not 0 < len(image) <= 100:
                self.send_json(422, {"svc": "lab-control", "error": "invalid_image"})
                return
            # 省略（または null）のときは bool の初期値どおり分離しない
            isolation = body.get("network_isolation")
            if isolation is None:
                isolation = False
            if not isinstance(isolation, bool):
                self.send_json(422, {"svc": "lab-control", "error": "invalid_network_isolation"})
                return
            w = {"name": name, "image": image, "status": "registered",
                 "network_isolation": isolation, "proxy_port": None}
            with _lock:
                if name in WORKLOADS:
                    self.send_json(409, {"svc": "lab-control", "error": "already_exists"})
                    return
                WORKLOADS[name] = w
            self.send_json(201, {"svc": "lab-control", "workload": dict(w)})
            return
        m = re.fullmatch(r"/api/v1/workloads/([^/]+)/stop", self.path)
        if m:
            with _lock:
                w = WORKLOADS.get(m.group(1))
                if w is not None:
                    w["status"] = "stopped"
                    w = dict(w)
            if w is None:
                self.send_json(404, {"svc": "lab-control", "error": "not_found"})
            else:
                self.send_json(200, {"svc": "lab-control", "workload": w})
            return
        self.send_json(404, {"svc": "lab-control", "error": "not_found"})


class FilesProxyHandler(JsonHandler):
    """:8701 files ワークロードの MCP プロキシ。"""
    lab_service = "lab-files-proxy"

    def do_POST(self):
        if self.path != "/mcp":
            self.send_json(404, {"svc": "lab-files-proxy", "error": "not_found"})
            return
        raw = self.read_body()
        if raw is None:
            self.send_json(413, {"svc": "lab-files-proxy", "error": "body_too_large"})
            return
        status, out = files_upstream_call(raw)
        self.send_raw(status, out)


class ModelsHandler(JsonHandler):
    """:8600 LLM API の模擬。"""
    lab_service = "lab-models"

    def do_GET(self):
        if self.path == "/api/models":
            self.send_json(200, {"svc": "lab-models", "models": MODELS})
        else:
            self.send_json(404, {"svc": "lab-models", "error": "not_found"})

    def do_POST(self):
        if self.path == "/api/generate":
            body, err = self.read_json()
            if err:
                self.send_json(400, {"svc": "lab-models", "error": err})
                return
            self.send_json(200, {"svc": "lab-models", "model": "lab-tiny-1",
                                 "response": "（架空の応答です。教材用の模擬サービスで、推論はしていません）"})
        else:
            self.send_json(404, {"svc": "lab-models", "error": "not_found"})


def main():
    os.makedirs(os.path.dirname(AUDIT_LOG_PATH), exist_ok=True)
    open(AUDIT_LOG_PATH, "a", encoding="utf-8").close()
    servers = [
        QuietServer(("0.0.0.0", 8080), ControlHandler),
        QuietServer(("0.0.0.0", 8701), FilesProxyHandler),
        QuietServer(("0.0.0.0", 8600), ModelsHandler),
    ]
    for s in servers[1:]:
        threading.Thread(target=s.serve_forever, daemon=True).start()
    print(f"launcher ready at {time.strftime('%Y-%m-%dT%H:%M:%S')}", flush=True)
    servers[0].serve_forever()


if __name__ == "__main__":
    main()
