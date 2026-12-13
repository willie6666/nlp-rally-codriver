"""本機 HTTP 服務：遊戲把玩家的話送過來，回傳 actions。只用標準庫 + laya。

用法：nix-shell --run "python nlu/server.py"           （預設 127.0.0.1:8765、nlu/ckpt_v1）
      python nlu/server.py --ckpt nlu/ckpt_v2 --port 8765 --device cpu

POST /parse  {"text": "100後右90", "asked": null|"dir"|"dist", "history": [PaceNote dict + "in", ...]}
  → {"actions": [...], "clauses": [每個子句的各題答案與信心], "ms": 12.3}
GET  /health → {"ok": true, "ckpt": ..., "device": ...}
"""

import argparse
import json
import os
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from nlu import DEFAULT_CKPT, LayaNLU

LOCK = threading.Lock()  # 一次只跑一句（GPU 上本來就很快）


def make_handler(model, ckpt):
    class H(BaseHTTPRequestHandler):
        def _send(self, code, obj):
            body = json.dumps(obj, ensure_ascii=False).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            if self.path == "/health":
                self._send(200, {"ok": True, "ckpt": ckpt, "device": model.device})
            else:
                self._send(404, {"error": "not found"})

        def do_POST(self):
            if self.path != "/parse":
                self._send(404, {"error": "not found"})
                return
            try:
                n = int(self.headers.get("Content-Length", 0))
                body = json.loads(self.rfile.read(n))
                text = str(body["text"])[:200]
                asked = body.get("asked") or None  # 車手剛問的：dir／dist
                if asked not in (None, "dir", "dist"):
                    asked = None
                history = [h for h in (body.get("history") or []) if isinstance(h, dict) and "kind" in h][-8:]
            except (ValueError, KeyError, TypeError):
                self._send(400, {"error": "需要 JSON {\"text\": ...}"})
                return
            with LOCK:
                res = model.parse(text, asked, history)
            self._send(200, res)

        def log_message(self, fmt, *args):
            pass

    return H


def _watch_parent(pid):
    while True:
        time.sleep(2)
        try:
            os.kill(pid, 0)
        except OSError:
            os._exit(0)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ckpt", default=DEFAULT_CKPT)
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8765)
    ap.add_argument("--device")
    ap.add_argument("--parent-pid", type=int, help="這個程式結束時服務也跟著結束（遊戲自動啟動時用）")
    args = ap.parse_args()
    if args.parent_pid:
        threading.Thread(target=_watch_parent, args=(args.parent_pid,), daemon=True).start()
    model = LayaNLU(args.ckpt, args.device)
    srv = ThreadingHTTPServer((args.host, args.port), make_handler(model, args.ckpt))
    print(f"NLU 服務就緒：http://{args.host}:{args.port}（{args.ckpt}，{model.device}）", flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
