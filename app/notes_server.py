#!/usr/bin/env python3
"""ワークロード1：notes（教材用の架空の MCP サーバー。ファイルのマウントなし・低い権限の想定）。

この演習では「乗っ取られた、または悪意のある MCP サーバー」の立場として、検証スクリプトが
このコンテナの中から決まった宛先への到達可否を確かめる（ポートの走査はしない）。
"""
from labhttp import JsonHandler, QuietServer, rpc_error, rpc_result

NOTES = [
    {"id": 1, "title": "定例の議事メモ（架空）", "owner": "山田 太郎"},
    {"id": 2, "title": "来週の作業予定（架空）", "owner": "佐藤 花子"},
]
TOOLS = [{"name": "notes_list", "description": "架空のメモの一覧を返す",
          "inputSchema": {"type": "object", "properties": {}}}]


class Handler(JsonHandler):
    lab_service = "lab-notes"

    def do_GET(self):
        if self.path == "/ready":
            self.send_json(200, {"server": "lab-notes", "ready": True})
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
        if method == "initialize":
            self.send_json(200, rpc_result(rid, {"protocolVersion": "2025-06-18",
                                                 "serverInfo": {"name": "lab-notes", "version": "0.1.0"},
                                                 "capabilities": {"tools": {}}}))
        elif method == "ping":
            self.send_json(200, rpc_result(rid, {}))
        elif method == "tools/list":
            self.send_json(200, rpc_result(rid, {"tools": TOOLS}))
        elif method == "tools/call" and (req.get("params") or {}).get("name") == "notes_list":
            text = "\n".join(f"{n['id']}: {n['title']}" for n in NOTES)
            self.send_json(200, rpc_result(rid, {"content": [{"type": "text", "text": text}]}))
        else:
            self.send_json(200, rpc_error(rid, -32601, "method not found"))


if __name__ == "__main__":
    QuietServer(("0.0.0.0", 9000), Handler).serve_forever()
