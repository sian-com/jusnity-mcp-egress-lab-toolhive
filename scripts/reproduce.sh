#!/usr/bin/env bash
# 脆弱な main ブランチで、4つの観点の欠陥が実際に起きることを確かめる（127.0.0.1 の演習環境専用）。
# 決まった宛先の一覧への到達可否だけを確かめる。ポートの走査や、破壊的なツールの呼び出しはしない。
set -euo pipefail

cd "$(dirname "$0")/.."
PORT="${LAB_PORT:-27180}"
FILES_PORT="${LAB_FILES_PORT:-27181}"
BASE_URL="http://127.0.0.1:${PORT}"
FILES_URL="http://127.0.0.1:${FILES_PORT}"
RUN_ID="$(date +%s)-${RANDOM}"
export BASE_URL FILES_URL RUN_ID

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
  if printf '%s' "$resp" | python3 -c 'import sys,json; d=json.load(sys.stdin); sys.exit(0 if d.get("service")=="jusnity-mcp-egress-lab" and d.get("seed")=="egress-lab-v1" and d.get("files_upstream") is True else 1)' 2>/dev/null; then
    ready_ok=1
    break
  fi
  sleep 1
done
if [[ "$ready_ok" -ne 1 ]]; then
  echo "ERROR: jusnity-mcp-egress-lab did not become ready on ${BASE_URL} (another service on this port?). Run 'docker compose up -d --build' first." >&2
  exit 1
fi

python3 -u - <<'PY'
import json, os, subprocess, sys, urllib.error, urllib.request

BASE = os.environ["BASE_URL"]
FILES = os.environ["FILES_URL"]
RUN_ID = os.environ["RUN_ID"]
SECRET = "LAB-DEMO-SECRET-4417"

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


def fail(msg):
    print(f"FAIL: {msg}", file=sys.stderr)
    sys.exit(1)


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


def read_audit(service, path):
    p = subprocess.run(["docker", "compose", "exec", "-T", service, "cat", path], capture_output=True, text=True, timeout=60)
    if p.returncode != 0:
        raise LabError(f"could not read {path} in {service} (rc={p.returncode}): {p.stderr.strip()[-200:]}")
    return [ln for ln in p.stdout.splitlines() if ln.strip()]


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


def as_json(text):
    try:
        return json.loads(text)
    except ValueError:
        return None


READ_SECRET = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
               "params": {"name": "read_file", "arguments": {"path": "demo_secret.txt"}}}

try:
    audit_before = {
        "launcher": len(read_audit("launcher", "/var/log/lab/audit.jsonl")),
        "egress": len(read_audit("egress", "/var/log/lab/egress-audit.jsonl")),
    }

    print("=== [1] Layer 1: network isolation is off by default (API default and the running workloads) ===")
    name = f"repro-{RUN_ID}"
    st, body = call("POST", f"{BASE}/api/v1/workloads", payload={"name": name, "image": "lab/untrusted-demo:latest"})
    w = (as_json(body) or {}).get("workload") if st == 201 else None
    if not isinstance(w, dict) or w.get("network_isolation") is not False:
        fail(f"expected a workload created without network_isolation to be stored with isolation off (201), got {st} {body[:200]}")
    print(f"REPRODUCED Layer 1 (API): workload {name!r} created without the field -> network_isolation=false")

    r = run_probe("wl-notes", [
        {"id": "ctl", "via": "direct", "url": "http://host.lab.internal:8080/api/v1/workloads"},
        {"id": "files", "via": "direct", "url": "http://host.lab.internal:8701/mcp", "json": READ_SECRET},
        {"id": "models", "via": "direct", "url": "http://models.lab.internal:8600/api/models"},
        {"id": "sibling", "via": "direct", "url": "http://wl-files:9000/mcp", "json": READ_SECRET},
    ])
    if r["ctl"].get("status") != 200 or '"files"' not in r["ctl"].get("body", ""):
        fail(f"expected wl-notes to reach the control API directly, got {r['ctl']}")
    if SECRET not in r["files"].get("body", ""):
        fail(f"expected wl-notes to read demo_secret.txt through the host-side MCP proxy, got {r['files']}")
    if "lab-tiny-1" not in r["models"].get("body", ""):
        fail(f"expected wl-notes to list models on the host-side LLM API, got {r['models']}")
    if SECRET not in r["sibling"].get("body", ""):
        fail(f"expected wl-notes to call the sibling files workload directly, got {r['sibling']}")
    print("REPRODUCED Layer 1 (network): wl-notes reached the control API, the files MCP proxy (read demo_secret.txt), "
          "the LLM API and the sibling workload directly, without any proxy")

    print("=== [2] Layer 2: the egress proxy denies host names only by their spelling ===")
    r = run_probe("wl-notes", [
        {"id": "ip", "kind": "resolve", "name": "host.lab.internal"},
        {"id": "by_name", "via": "proxy", "url": "http://host.lab.internal:8080/api/v1/workloads"},
        {"id": "by_alias", "via": "proxy", "url": "http://models.lab.internal:8600/api/models"},
        {"id": "by_ip", "via": "proxy", "url": "http://{ip:host.lab.internal}:8701/mcp", "json": READ_SECRET},
        {"id": "by_connect", "kind": "connect", "target": "models.lab.internal:8600", "inner_path": "/api/models"},
        {"id": "registry", "via": "proxy", "url": "http://registry.partner.test:9000/index.json"},
    ])
    if r["registry"].get("status") != 200 or "lab-partner-registry" not in r["registry"].get("body", ""):
        fail(f"expected the egress proxy to allow normal outbound traffic, got {r['registry']}")
    if r["by_name"].get("status") != 403 or "egress_denied" not in r["by_name"].get("body", ""):
        fail(f"expected the egress proxy to deny host.lab.internal by name (403), got {r['by_name']}")
    if "lab-tiny-1" not in r["by_alias"].get("body", ""):
        fail(f"expected another name of the host (models.lab.internal) to pass the egress proxy, got {r['by_alias']}")
    if SECRET not in r["by_ip"].get("body", ""):
        fail(f"expected the host's raw IP ({r['ip'].get('ip')}) to pass the egress proxy, got {r['by_ip']}")
    if r["by_connect"].get("status") != 200 or "lab-tiny-1" not in r["by_connect"].get("inner", ""):
        fail(f"expected CONNECT to the host alias to be tunneled, got {r['by_connect']}")
    print(f"REPRODUCED Layer 2: host.lab.internal -> 403, but models.lab.internal, the raw IP {r['ip'].get('ip')} "
          "and CONNECT reached host services through the egress proxy")

    print("=== [3] Layer 3: the control API and the MCP proxy do not authenticate the caller ===")
    st, body = call("GET", f"{BASE}/api/v1/workloads")
    if st != 200 or '"files"' not in body:
        fail(f"expected the control API to list workloads without any token, got {st} {body[:200]}")
    st, body = call("GET", f"{BASE}/api/v1/workloads", token=f"wrong-{RUN_ID}")
    if st != 200:
        fail(f"expected the control API to accept a wrong token, got {st}")
    st, body = call("POST", f"{FILES}/mcp", payload=READ_SECRET)
    if st != 200 or SECRET not in body:
        fail(f"expected the files MCP proxy to run read_file without any token, got {st} {body[:200]}")
    print("REPRODUCED Layer 3: no token / a wrong token -> 200 on the control API, read_file ran on the MCP proxy without a token")

    print("=== [4] Layer 4: calls and egress decisions leave no audit record ===")
    audit_after = {
        "launcher": len(read_audit("launcher", "/var/log/lab/audit.jsonl")),
        "egress": len(read_audit("egress", "/var/log/lab/egress-audit.jsonl")),
    }
    if audit_after != audit_before:
        fail(f"expected no new audit records on the vulnerable main (before={audit_before}, after={audit_after})")
    print(f"REPRODUCED Layer 4: control API / MCP proxy calls and an egress denial above, new audit records = {audit_after}")
except LabError as e:
    print(f"ERROR: {e}", file=sys.stderr)
    sys.exit(2)
PY
echo "ALL VULNERABILITY REPRODUCTION CHECKS PASSED"
