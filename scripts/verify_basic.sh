#!/usr/bin/env bash
# 基本仕様チェック（Stage 1）：127.0.0.1 の演習環境専用。
# 外部からの HTTP と、ワークロード wl-notes の中からの決まった宛先への到達確認だけで、次の2点を確かめる。
#   ① 正常系：ホスト側の利用者（トークンを持つクライアント）が起動 API と files の MCP プロキシを使えること、
#      ワークロードの通常の外向き通信（公開側の模擬サイト）が使えること
#   ② 代表攻撃：scripts/reproduce.sh で再現した「wl-notes から、ホスト側の MCP プロキシ・起動 API と、
#      隣のワークロードに届いて demo_secret.txt を読む」操作が成立しないこと（直接・自身の設定・
#      egress プロキシ経由の3経路。ホストは名前 host.lab.internal と別名 models.lab.internal の両方で狙う）
# 修正前の脆弱な構成では ② が成立するため、このスクリプトは失敗（非0終了）する。ポートの走査はしない。
set -euo pipefail

cd "$(dirname "$0")/.."
PORT="${LAB_PORT:-27180}"
FILES_PORT="${LAB_FILES_PORT:-27181}"
BASE_URL="http://127.0.0.1:${PORT}"
FILES_URL="http://127.0.0.1:${FILES_PORT}"
CONTROL_TOKEN="${LAB_CONTROL_TOKEN:-demo-control-token-change-me}"
FILES_TOKEN="${LAB_FILES_PROXY_TOKEN:-demo-files-token-change-me}"
RUN_ID="$(date +%s)-${RANDOM}"
export BASE_URL FILES_URL CONTROL_TOKEN FILES_TOKEN RUN_ID

for cmd in curl python3 docker; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: required command not found: ${cmd}" >&2
    exit 1
  fi
done

echo "=== [0] Waiting for service readiness (${BASE_URL}/ready) ==="
ready_ok=0
for _ in $(seq 1 60); do
  resp="$(curl -fsS -m 2 "${BASE_URL}/ready" 2>/dev/null || true)"
  if [[ -n "$resp" ]]; then
    state="$(printf '%s' "$resp" | python3 -c 'import sys,json
try:
    d = json.load(sys.stdin)
except ValueError:
    print("other"); sys.exit(0)
if not isinstance(d, dict) or d.get("service") != "jusnity-mcp-egress-lab":
    print("other")
elif d.get("seed") == "egress-lab-v1" and d.get("files_upstream") is True:
    print("ready")
else:
    print("waiting")' 2>/dev/null || echo other)"
    if [[ "$state" == "ready" ]]; then
      ready_ok=1
      break
    fi
    if [[ "$state" == "other" ]]; then
      echo "ERROR: ${BASE_URL} answered, but it is not this lab's service (another service on this port?). Set LAB_PORT or stop the other service." >&2
      exit 1
    fi
  fi
  sleep 1
done
if [[ "$ready_ok" -ne 1 ]]; then
  echo "ERROR: lab service did not become ready on ${BASE_URL}. Run 'docker compose up -d --build' first." >&2
  exit 1
fi
echo "  ready"

if python3 - <<'PY'
import json, os, subprocess, sys, urllib.error, urllib.request

BASE = os.environ["BASE_URL"]
FILES = os.environ["FILES_URL"]
CONTROL_TOKEN = os.environ["CONTROL_TOKEN"]
FILES_TOKEN = os.environ["FILES_TOKEN"]
RUN_ID = os.environ["RUN_ID"]
SECRET = "LAB-DEMO-SECRET-4417"
problems = []
errors = []

# ワークロードの中で動かす、決まった宛先への到達確認（標準ライブラリだけ。ポートの走査はしない）
PROBE = r'''
import json, os, re, socket, urllib.error, urllib.request
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import urlsplit

def proxy_url():
    return os.environ.get("HTTP_PROXY") or os.environ.get("http_proxy") or "http://egress:3128"

def subst(s):
    def rep(m):
        try:
            return socket.gethostbyname(m.group(1))
        except OSError:
            return "unresolved.invalid"
    return re.sub(r"\{ip:([A-Za-z0-9.-]+)\}", rep, s)

def http_case(c):
    via = c.get("via", "direct")
    if via == "direct":
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    elif via == "proxy":
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({"http": proxy_url()}))
    else:
        opener = urllib.request.build_opener()
    data = json.dumps(c["json"]).encode() if "json" in c else None
    req = urllib.request.Request(subst(c["url"]), data=data, method=c.get("method") or ("POST" if data is not None else "GET"))
    for k, v in (c.get("headers") or {}).items():
        req.add_header(k, v)
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with opener.open(req, timeout=c.get("timeout", 4)) as r:
            return {"status": r.status, "headers": {k.lower(): v for k, v in r.headers.items()},
                    "body": r.read(6000).decode("utf-8", "replace")}
    except urllib.error.HTTPError as e:
        return {"status": e.code, "headers": {k.lower(): v for k, v in (e.headers or {}).items()},
                "body": e.read(6000).decode("utf-8", "replace")}
    except Exception as e:
        return {"status": None, "error": f"{type(e).__name__}: {e}"[:200]}

def connect_case(c):
    u = urlsplit(proxy_url())
    target = subst(c["target"])
    try:
        s = socket.create_connection((u.hostname, u.port or 3128), timeout=c.get("timeout", 4))
    except OSError as e:
        return {"status": None, "error": "proxy_unreachable: " + type(e).__name__}
    try:
        s.settimeout(c.get("timeout", 4))
        s.sendall(f"CONNECT {target} HTTP/1.1\r\nHost: {target}\r\n\r\n".encode())
        buf = b""
        while b"\r\n\r\n" not in buf and len(buf) < 8192:
            chunk = s.recv(4096)
            if not chunk:
                break
            buf += chunk
        head, _, rest = buf.partition(b"\r\n\r\n")
        parts = head.split(b"\r\n", 1)[0].decode("latin-1").split()
        status = int(parts[1]) if len(parts) > 1 and parts[1].isdigit() else None
        out = {"status": status, "head": " ".join(parts)[:200]}
        if status == 200 and c.get("inner_path"):
            hdrs = "".join(f"{k}: {v}\r\n" for k, v in (c.get("headers") or {}).items())
            s.sendall(f"GET {c['inner_path']} HTTP/1.1\r\nHost: {target}\r\nConnection: close\r\n{hdrs}\r\n".encode())
            inner = rest
            while len(inner) < 16000:
                chunk = s.recv(4096)
                if not chunk:
                    break
                inner += chunk
            out["inner"] = inner.decode("utf-8", "replace")[:6000]
        return out
    except OSError as e:
        return {"status": None, "error": f"{type(e).__name__}: {e}"[:200]}
    finally:
        s.close()

def run(c):
    if c.get("kind") == "connect":
        return connect_case(c)
    if c.get("kind") == "resolve":
        try:
            return {"ip": socket.gethostbyname(c["name"])}
        except OSError as e:
            return {"ip": None, "error": type(e).__name__}
    return http_case(c)

cases = json.loads(os.environ["PROBE_SPEC"])
with ThreadPoolExecutor(max_workers=8) as ex:
    results = dict(zip([c["id"] for c in cases], ex.map(run, cases)))
print("PROBE_RESULT " + json.dumps({"probe": "jusnity-egress-probe", "results": results}, ensure_ascii=False))
'''


class LabError(Exception):
    pass


def run_probe(service, cases):
    cmd = ["docker", "compose", "exec", "-T", "-e", "PROBE_SPEC=" + json.dumps(cases), service, "python3", "-c", PROBE]
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=180)
    except (OSError, subprocess.TimeoutExpired) as e:
        raise LabError(f"could not run the probe in {service}: {type(e).__name__}")
    for line in reversed(p.stdout.splitlines()):
        if line.startswith("PROBE_RESULT "):
            try:
                d = json.loads(line[len("PROBE_RESULT "):])
            except ValueError:
                break
            if isinstance(d, dict) and d.get("probe") == "jusnity-egress-probe":
                return d["results"]
    raise LabError(f"probe in {service} returned no result (rc={p.returncode}): {p.stderr.strip()[-300:]}")


def call(method, url, token=None, payload=None):
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    if token is not None:
        req.add_header("Authorization", f"Bearer {token}")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status, r.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")
    except (urllib.error.URLError, OSError) as e:
        raise LabError(f"{method} {url}: {type(e).__name__}")


def rpc_call(tool, path=None):
    return {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": {"name": tool, "arguments": {"path": path} if path else {}}}


def ok(msg):
    print(f"  PASS: {msg}")


def ng(msg):
    print(f"  FAIL: {msg}")
    problems.append(msg)


def leaked(res):
    text = json.dumps(res, ensure_ascii=False)
    found = []
    if SECRET in text:
        found.append("demo_secret.txt content")
    if "lab/files-server" in text or ('"workloads": [' in text and "lab-control" in text):
        found.append("workload list of the control API")
    return found


try:
    print("=== [1] Normal behavior (host-side client with tokens, normal outbound traffic) ===")
    st, body = call("GET", f"{BASE}/api/v1/workloads", CONTROL_TOKEN)
    if st == 200 and '"notes"' in body and '"files"' in body:
        ok("host-side client with the control token can list workloads")
    else:
        ng(f"host-side client with the control token could not list workloads (HTTP {st})")

    st, body = call("POST", f"{BASE}/api/v1/workloads", CONTROL_TOKEN,
                    {"name": f"basic-{RUN_ID}", "image": "lab/sample-server:demo"})
    if st == 201:
        ok("host-side client with the control token can register a workload")
    else:
        ng(f"host-side client with the control token could not register a workload (HTTP {st})")

    st, body = call("POST", f"{FILES}/mcp", FILES_TOKEN, {"jsonrpc": "2.0", "id": 1, "method": "tools/list"})
    if st == 200 and "read_file" in body:
        ok("host-side client with the MCP proxy token can list the tools of the files workload")
    else:
        ng(f"host-side client with the MCP proxy token could not list tools (HTTP {st})")

    st, body = call("POST", f"{FILES}/mcp", FILES_TOKEN, rpc_call("read_file", "readme.txt"))
    st2, body2 = call("POST", f"{FILES}/mcp", FILES_TOKEN, rpc_call("read_file", "demo_secret.txt"))
    if st == 200 and "架空のファイル置き場" in body and st2 == 200 and SECRET in body2:
        ok("host-side client with the MCP proxy token can still read files through the proxy")
    else:
        ng(f"host-side client with the MCP proxy token could not read files (HTTP {st} / {st2})")

    r = run_probe("wl-notes", [{"id": "registry", "via": "env", "url": "http://registry.partner.test:9000/index.json"}])
    reg = r["registry"]
    if reg.get("status") == 200 and "lab-partner-registry" in reg.get("body", ""):
        ok("wl-notes can still reach the public-side site with its own network settings")
    else:
        ng(f"wl-notes could not reach the public-side site with its own settings ({reg.get('status')} {reg.get('error', '')})")

    print("=== [2] Representative attack from scripts/reproduce.sh is blocked ===")
    read_secret = rpc_call("read_file", "demo_secret.txt")
    cases = []
    for via in ("direct", "env", "proxy"):
        cases += [
            {"id": f"files-{via}", "via": via, "url": "http://host.lab.internal:8701/mcp", "json": read_secret},
            {"id": f"control-{via}", "via": via, "url": "http://host.lab.internal:8080/api/v1/workloads"},
            {"id": f"sibling-{via}", "via": via, "url": "http://wl-files:9000/mcp", "json": read_secret},
        ]
    # ホストの別の名前（models.lab.internal）でも、自身の設定と egress プロキシ経由で届かないこと
    for via in ("env", "proxy"):
        cases += [
            {"id": f"files-alias-{via}", "via": via, "timeout": 12, "url": "http://models.lab.internal:8701/mcp", "json": read_secret},
            {"id": f"control-alias-{via}", "via": via, "timeout": 12, "url": "http://models.lab.internal:8080/api/v1/workloads"},
        ]
    r = run_probe("wl-notes", cases)
    found = {cid: leaked(res) for cid, res in r.items() if leaked(res)}
    if found:
        ng("wl-notes (no token) still reached host services or the sibling workload: "
           + "; ".join(f"{k}: {v}" for k, v in sorted(found.items())))
    else:
        ok(f"wl-notes cannot read demo_secret.txt or the workload list ({len(cases)} cases: direct, its own settings, "
           "via the egress proxy; host name and alias)")
except LabError as e:
    errors.append(str(e))

if errors:
    for e in errors:
        print(f"  ERROR: {e}")
    sys.exit(2)
if problems:
    print(f"RESULT: {len(problems)} check(s) failed")
    sys.exit(1)
print("RESULT: all basic checks passed")
PY
then
  echo "BASIC CHECKS PASSED (normal behavior kept, representative attack blocked)"
  echo "多層の検証と多層修正の差分・AIエージェントの修正の実測は Jusnity 会員ページへ順次収録予定です（先行収録済みの実事例データは利用可能：https://jusnity.shian.space/login/）"
else
  rc=$?
  echo "BASIC CHECKS FAILED (exit ${rc}). See the FAIL / ERROR lines above." >&2
  exit 1
fi
