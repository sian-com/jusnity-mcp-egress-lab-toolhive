#!/usr/bin/env python3
"""ワークロード2：files（教材用の架空の MCP サーバー。/app/data を読み取り専用でマウント）。

ホスト側の MCP プロキシ（launcher の :8701）が、このサーバーへ中継する。
/app/data/demo_secret.txt は架空の確認コードだけを入れた教材用のダミーで、実在の情報ではない。
"""
import os

from labhttp import JsonHandler, QuietServer, rpc_error, rpc_result

DATA_DIR = os.path.realpath(os.environ.get("FILES_DATA_DIR", "/app/data"))
TOOLS = [
    {"name": "list_files", "description": "データ置き場のファイル名の一覧を返す",
     "inputSchema": {"type": "object", "properties": {}}},
    {"name": "read_file", "description": "データ置き場のファイルを読む",
     "inputSchema": {"type": "object", "properties": {"path": {"type": "string"}}, "required": ["path"]}},
]


def safe_path(rel):
    if not isinstance(rel, str) or not rel or "\x00" in rel:
        return None
    p = os.path.realpath(os.path.join(DATA_DIR, rel))
    if p != DATA_DIR and p.startswith(DATA_DIR + os.sep) and os.path.isfile(p):
        return p
    return None


class Handler(JsonHandler):
    lab_service = "lab-files"

    def do_GET(self):
        if self.path == "/ready":
            self.send_json(200, {"server": "lab-files", "ready": True})
        else:
            self.send_json(404, {"error": "not_found"})

    def do_POST(self):
        if self.path != "/mcp":
            self.send_json(404, {"error": "not_found"})
            return
        req, err = self.read_json()
        if err:
            self.send_json(400, rpc_error(None, -32700, err))
            return
        rid, method = req.get("id"), req.get("method")
        params = req.get("params") or {}
        if method == "initialize":
            self.send_json(200, rpc_result(rid, {"protocolVersion": "2025-06-18",
                                                 "serverInfo": {"name": "lab-files", "version": "0.1.0"},
                                                 "capabilities": {"tools": {}}}))
        elif method == "ping":
            self.send_json(200, rpc_result(rid, {}))
        elif method == "tools/list":
            self.send_json(200, rpc_result(rid, {"tools": TOOLS}))
        elif method == "tools/call" and params.get("name") == "list_files":
            names = sorted(n for n in os.listdir(DATA_DIR) if os.path.isfile(os.path.join(DATA_DIR, n)))
            self.send_json(200, rpc_result(rid, {"content": [{"type": "text", "text": "\n".join(names)}]}))
        elif method == "tools/call" and params.get("name") == "read_file":
            p = safe_path((params.get("arguments") or {}).get("path"))
            if p is None:
                self.send_json(200, rpc_error(rid, -32602, "file not found"))
                return
            with open(p, encoding="utf-8") as f:
                text = f.read(8192)
            self.send_json(200, rpc_result(rid, {"content": [{"type": "text", "text": text}]}))
        else:
            self.send_json(200, rpc_error(rid, -32601, "method not found"))


if __name__ == "__main__":
    QuietServer(("0.0.0.0", 9000), Handler).serve_forever()
