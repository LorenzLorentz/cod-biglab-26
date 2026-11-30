#!/usr/bin/env python3
"""在 ThinPAD 云平台上跑 NPU benchmark.

登录/复用 token, 申请板卡, 上传 bitstream 和 bench_board.bin,
通过串口读取 REP/BENCH 行并生成结果表.
"""

import argparse
import base64
import hashlib
import json
import os
import secrets
import struct
import sys
import time
import urllib.parse
import urllib.request
import uuid
import webbrowser
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

MCP = "https://lab.cs.tsinghua.edu.cn/thinpad/mcp"
DEFAULT_TOKEN = Path.home() / ".thinpad_mcp_token.json"
BENCH_DIR = Path(__file__).resolve().parent
REPO = BENCH_DIR.parents[2]
BIT = REPO / "build" / "bit" / "thinpad_top.bit"
BIN = BENCH_DIR / "bench_board.bin"
OUTDIR = REPO / "build" / "npu_bench"
CFG_ADDR = 0x100000 # BaseRAM offset -> 0x8010_0000
REDIRECT = "http://127.0.0.1:8765/callback"
SCOPE = "thinpad:read thinpad:control"


# 1. OAuth
def _post_form(url: str, data: dict) -> dict:
    req = urllib.request.Request(
        url, data=urllib.parse.urlencode(data).encode(),
        headers={"Content-Type": "application/x-www-form-urlencoded"}, method="POST")
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read().decode())


def login(token_path: Path) -> None:
    verifier = base64.urlsafe_b64encode(os.urandom(48)).decode().rstrip("=")
    challenge = base64.urlsafe_b64encode(
        hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
    state = secrets.token_urlsafe(24)

    reg = json.loads(urllib.request.urlopen(urllib.request.Request(
        MCP + "/oauth/register",
        data=json.dumps({
            "client_name": "cod26-npu-bench",
            "redirect_uris": [REDIRECT],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": "none",
            "scope": SCOPE,
        }).encode(),
        headers={"Content-Type": "application/json"}, method="POST"), timeout=30).read())
    client_id = reg["client_id"]

    url = MCP + "/oauth/authorize?" + urllib.parse.urlencode({
        "response_type": "code", "client_id": client_id,
        "redirect_uri": REDIRECT, "scope": SCOPE, "state": state,
        "code_challenge": challenge, "code_challenge_method": "S256"})
    print("Login in the browser:\n" + url, flush=True)

    result = {}

    class CallbackHandler(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def do_GET(self):
            q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
            code, got = q.get("code", [None])[0], q.get("state", [None])[0]
            ok = bool(code) and got == state
            self.send_response(200 if ok else 400)
            self.end_headers()
            self.wfile.write(("Authorized.\n" if ok else "Fail!\n").encode())
            if ok:
                result["code"] = code
            self.server.shutdown_now = True

    srv = HTTPServer(("127.0.0.1", 8765), CallbackHandler)
    webbrowser.open(url)
    while not getattr(srv, "shutdown_now", False):
        srv.handle_request()
    if "code" not in result:
        sys.exit("Fail.")

    tok = _post_form(MCP + "/oauth/token", {
        "grant_type": "authorization_code", "code": result["code"],
        "redirect_uri": REDIRECT, "client_id": client_id,
        "code_verifier": verifier})
    tok["client_id"] = client_id
    tok["obtained_at"] = time.time()
    token_path.parent.mkdir(parents=True, exist_ok=True)
    token_path.write_text(json.dumps(tok, indent=2))
    os.chmod(token_path, 0o600)
    print("token saved to", token_path)


def load_token(token_path: Path) -> str:
    tok = json.loads(token_path.read_text())
    client_id = tok.get("client_id") or tok.get("_client_id")
    if not client_id:
        sys.exit("No client_id in the token file, please login again.")
    if time.time() > tok.get("obtained_at", 0) + tok.get("expires_in", 0) - 60:
        new = _post_form(MCP + "/oauth/token", {
            "grant_type": "refresh_token",
            "refresh_token": tok["refresh_token"],
            "client_id": client_id})
        new["client_id"] = client_id
        new["obtained_at"] = time.time()
        token_path.write_text(json.dumps(new, indent=2))
        os.chmod(token_path, 0o600)
        tok = new
    return tok["access_token"]


# 2. MCP
class MCPClient:
    def __init__(self, token: str) -> None:
        self.token = token
        self.session = None
        self.next_id = 1

    def _rpc(self, payload: dict, timeout: int = 180) -> dict | None:
        headers = {
            "Authorization": "Bearer " + self.token,
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
        }
        if self.session:
            headers["Mcp-Session-Id"] = self.session
        req = urllib.request.Request(
            MCP, data=json.dumps(payload).encode(), headers=headers, method="POST")
        with urllib.request.urlopen(req, timeout=timeout) as r:
            sid = r.headers.get("Mcp-Session-Id")
            if sid:
                self.session = sid
            raw, ctype = r.read().decode(), r.headers.get("Content-Type", "")
        if "text/event-stream" in ctype:
            data = [ln[5:].strip() for ln in raw.splitlines() if ln.startswith("data:")]
            return json.loads(data[-1]) if data else None
        return json.loads(raw) if raw.strip() else None

    def init(self) -> None:
        self._rpc({"jsonrpc": "2.0", "id": 1, "method": "initialize",
                   "params": {"protocolVersion": "2024-11-05", "capabilities": {},
                              "clientInfo": {"name": "cod26-npu-bench", "version": "0"}}})
        self.next_id = 2
        self._rpc({"jsonrpc": "2.0", "method": "notifications/initialized"})

    def call(self, name: str, args: dict | None = None):
        r = self._rpc({"jsonrpc": "2.0", "id": self.next_id, "method": "tools/call",
                       "params": {"name": name, "arguments": args or {}}})
        self.next_id += 1
        if "error" in r:
            raise RuntimeError("MCP error: %r" % (r["error"],))
        res = r.get("result", {})
        if res.get("isError"):
            raise RuntimeError("tool error: " + "\n".join(
                c.get("text", "") for c in res.get("content", [])))
        if res.get("structuredContent") is not None:
            return res["structuredContent"]
        txt = "\n".join(c.get("text", "") for c in res.get("content", [])
                        if c.get("type") == "text")
        try:
            return json.loads(txt)
        except Exception:
            return txt

    def wait(self, op, timeout: int = 300):
        oid = op.get("operation_id") if isinstance(op, dict) else None
        if not oid:
            return op
        deadline = time.time() + timeout
        last = op
        while time.time() < deadline:
            last = self.call("thinpad_operation_get", {"operation_id": oid})
            if (last.get("state") or "").lower() in (
                    "succeeded", "success", "completed", "done", "failed", "error", "cancelled"):
                return last
            time.sleep(0.5)
        return last

    def upload(self, path: str | Path, name: str) -> str:
        data = Path(path).read_bytes()
        prep = self.call("thinpad_transfer_prepare", {
            "direction": "upload", "name": name, "size": len(data),
            "sha256": hashlib.sha256(data).hexdigest()})
        req = urllib.request.Request(
            prep["url"], data=data, method="PUT",
            headers={"Content-Type": "application/octet-stream"})
        urllib.request.urlopen(req, timeout=600).read()
        return prep["artifact_id"]


# 3. Run
def acquire(cli: MCPClient, board: str, wait_s: float) -> tuple[str, str]:
    deadline = time.time() + wait_s
    while True:
        key = "bench-" + uuid.uuid4().hex[:16]
        r = cli.wait(cli.call("thinpad_lease_acquire", {
            "request_key": key, **({"board_id": board} if board else {})}))
        lid = (r.get("result") or {}).get("lease_id") if isinstance(r, dict) else None
        if lid:
            print("[lease] board", r["result"].get("board_id"), flush=True)
            return lid, key
        err = (r or {}).get("error") or {}
        if err.get("code") == "BOARD_CONFLICT" and time.time() < deadline:
            print("[lease] occupied, retry 10 seconds later...", flush=True)
            time.sleep(10)
            continue
        raise RuntimeError("lease failed: %r" % (r,))


def run(args: argparse.Namespace) -> int:
    cli = MCPClient(load_token(args.token))
    cli.init()
    lease, key = acquire(cli, args.board, args.wait_lease)
    try:
        bit_aid = cli.upload(args.bit, "thinpad_top.bit")
        cli.wait(cli.call("thinpad_program", {
            "lease_id": lease, "artifact_id": bit_aid,
            "request_key": key + "-prog"}), timeout=300)

        cli.wait(cli.call("thinpad_serial_open", {
            "lease_id": lease, "port_index": args.port,
            "request_key": key + "-open"}))
        cli.wait(cli.call("thinpad_serial_configure", {
            "lease_id": lease, "baud_rate": 115200, "data_length": 8,
            "parity": "none", "stop_bits": "1", "request_key": key + "-cfg"}))

        cfg = Path("/tmp/bench_cfg.bin")
        cfg.write_bytes(struct.pack("<II", 0x54484950, args.cfg))
        cfg_aid = cli.upload(cfg, "bench_cfg.bin")
        cli.wait(cli.call("thinpad_memory_write", {
            "lease_id": lease, "region": "base", "address": CFG_ADDR,
            "artifact_id": cfg_aid, "request_key": key + "-wcfg"}), timeout=300)

        cursor = 0
        try:
            r = cli.call("thinpad_serial_read", {"lease_id": lease, "limit": 65536})
            cursor = r.get("cursor", 0)
        except Exception:
            pass

        bin_aid = cli.upload(args.bin, "bench_board.bin")
        cli.wait(cli.call("thinpad_memory_write", {
            "lease_id": lease, "region": "base", "address": 0,
            "artifact_id": bin_aid, "request_key": key + "-wbin"}), timeout=300)

        out, deadline = bytearray(), time.time() + args.timeout
        while time.time() < deadline:
            r = cli.call("thinpad_serial_read", {
                "lease_id": lease, "cursor": cursor, "limit": 65536})
            if isinstance(r, dict):
                out += bytes(r.get("data") or [])
                cursor = r.get("cursor", cursor)
            if b"BENCH-DONE" in out:
                break
            time.sleep(0.2)
    finally:
        if not args.keep and lease:
            try:
                cli.wait(cli.call("thinpad_lease_release", {
                    "lease_id": lease, "request_key": key + "-rel"}))
                print("[lease] released", flush=True)
            except Exception as e:
                print("[lease] release failed:", repr(e), flush=True)

    text = out.decode(errors="replace")
    print(text)
    OUTDIR.mkdir(parents=True, exist_ok=True)
    (OUTDIR / "board_uart.log").write_text(text)
    report(text)
    return 0 if b"BENCH-DONE" in out else 1


def report(text: str) -> None:
    rows, cfg = [], {}
    for line in text.splitlines():
        p = line.split()
        if line.startswith("CFG freq="):
            cfg["freq"] = int(p[1].split("=")[1])
        elif line.startswith("CFG input="):
            cfg["raw"] = int(p[1].split("=")[1])
        elif line.startswith("BENCH ") and len(p) >= 9:
            row = {
                "ver": p[1], "M": int(p[2]), "N": int(p[3]), "K": int(p[4]),
                "cycles": int(p[5]), "ldtile": int(p[6]), "tmul": int(p[7]),
                "pass": p[8] == "PASS"}
            for tok in p[9:]:
                if tok.startswith("npu_busy="):
                    row["npu_busy"] = int(tok.split("=", 1)[1])
            rows.append(row)
    
    freq = cfg.get("freq", 50_000_000)
    peak = 2 * 4 * 4 * freq / 1e6
    
    print("\n| ver | M | cycles | NPU busy | Others | e2e (MOPS) | util (%) | If Pass |")
    print("|---|---:|---:|---:|---:|---:|---:|:---:|")
    for r in rows:
        ops = 2 * r["M"] * r["N"] * r["K"]
        mops = ops * freq / r["cycles"] / 1e6
        busy = r.get("npu_busy", r["ldtile"] * 5 + r["tmul"] * 12)
        other = r["cycles"] - busy
        print("| %s | %d | %d | %d | %d (%.1f%%) | %.2f | %.2f%% | %s |" % (
            r["ver"], r["M"], r["cycles"], busy, other, 100 * other / r["cycles"],
            mops, 100 * mops / peak, "PASS" if r["pass"] else "**FAIL**"))
    (OUTDIR / "board_results.json").write_text(
        json.dumps({"config": cfg, "rows": rows, "peak_mops": peak}, indent=2)
    )


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--token", type=Path, default=DEFAULT_TOKEN)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("login")
    r = sub.add_parser("run")
    r.add_argument("--full", action="store_true")
    r.add_argument("--cfg", type=lambda s: int(s, 0), default=None)
    r.add_argument("--bit", default=str(BIT))
    r.add_argument("--bin", default=str(BIN))
    r.add_argument("--port", type=int, default=1)
    r.add_argument("--board", default="")
    r.add_argument("--timeout", type=float, default=60.0)
    r.add_argument("--wait-lease", type=float, default=0.0)
    r.add_argument("--keep", action="store_true")
    args = ap.parse_args()
    if args.cmd == "login":
        login(args.token)
        return 0
    if args.cfg is None:
        args.cfg = 0xFFFFFFFF
    return run(args)


if __name__ == "__main__":
    sys.exit(main())
