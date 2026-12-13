"""遊戲 HTTP 服務：預設同時提供 Laya 解析和語音辨識，也可分開部署。

用法：nix-shell --run "python nlu/server.py"           （預設 127.0.0.1:8765、nlu/ckpt_v91）
      python nlu/server.py --no-asr --host 192.168.1.10
      python nlu/server.py --asr-only --host 192.168.1.11 --port 8766

POST /parse  {"text": "100後右90", "asked": null|"dir"|"dist", "history": [PaceNote dict + "in", ...]}
  → {"actions": [...], "clauses": [每個子句的各題答案與信心], "ms": 12.3}
POST /asr    {"wav_b64": "<WAV 檔 base64>"}（按住 V 說話）
  → {"text": "右轉九十"（台灣繁體）, "raw": 模型原始輸出（簡體）, "ms": 150.0}
GET  /health → {"ok": true, "ckpt": Laya 路徑或 null, "device": ..., "asr": 模型名稱或 null}
"""

import argparse
import base64
import json
import os
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOCK = threading.Lock()  # 一次只跑一句（GPU 上本來就很快）


def make_handler(model, ckpt, asr=None, asr_error=""):
    class H(BaseHTTPRequestHandler):
        timeout = 10

        def _send(self, code, obj):
            body = json.dumps(obj, ensure_ascii=False).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            if self.path == "/health":
                self._send(200, {"ok": True, "ckpt": ckpt if model else None, "device": (model or asr).device,
                                 "asr": asr.model_id if asr else None, "asr_error": asr_error})
            else:
                self._send(404, {"error": "not found"})

        def _read_json(self, limit):
            n = int(self.headers.get("Content-Length", 0))
            if not 0 < n <= limit:
                raise ValueError("請求長度超出範圍")
            return json.loads(self.rfile.read(n))

        def _asr(self):
            if asr is None:
                self._send(503, {"error": "語音辨識沒有載入：" + (asr_error or "用了 --no-asr")})
                return
            try:
                data = base64.b64decode(self._read_json(8 * 1024 * 1024)["wav_b64"], validate=True)
            except (ValueError, KeyError, TypeError) as e:
                self._send(400, {"error": f"需要 JSON {{\"wav_b64\": ...}}（{e}）"})
                return
            try:
                with LOCK:
                    text, raw, ms = asr.transcribe_wav(data)
            except Exception as e:  # 壞掉的音檔等等：回錯誤，服務不要掛
                self._send(400, {"error": f"辨識失敗：{e}"})
                return
            self._send(200, {"text": text, "raw": raw, "ms": ms})

        def do_POST(self):
            if self.path == "/asr":
                self._asr()
                return
            if self.path != "/parse":
                self._send(404, {"error": "not found"})
                return
            if model is None:
                self._send(503, {"error": "這台只提供語音辨識（--asr-only）"})
                return
            try:
                body = self._read_json(64 * 1024)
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


def create_server(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--ckpt", help="Laya 模型目錄（預設 nlu/ckpt_v91）")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8765)
    ap.add_argument("--device")
    mode = ap.add_mutually_exclusive_group()
    mode.add_argument("--no-asr", action="store_true", help="只載入 Laya，提供 /parse")
    mode.add_argument("--asr-only", action="store_true", help="只載入語音辨識，提供 /asr")
    ap.add_argument("--asr-model", default=None,
                    help="語音辨識模型（預設 Qwen/Qwen3-ASR-0.6B-hf；也可以 MediaTek-Research/Breeze-ASR-25）")
    ap.add_argument("--parent-pid", type=int, help="這個程式結束時服務也跟著結束（遊戲自動啟動時用）")
    args = ap.parse_args(argv)
    if args.parent_pid:
        threading.Thread(target=_watch_parent, args=(args.parent_pid,), daemon=True).start()
    model = None
    if not args.asr_only:
        from nlu import DEFAULT_CKPT, LayaNLU
        args.ckpt = args.ckpt or DEFAULT_CKPT
        model = LayaNLU(args.ckpt, args.device)
    asr, asr_error = None, ""
    if not args.no_asr:
        try:
            from asr import ASR, DEFAULT_MODEL
            asr = ASR(model_id=args.asr_model or DEFAULT_MODEL, device=args.device)
        except Exception as e:  # 沒裝 opencc／soundfile、下載失敗…：文字解析照常
            if args.asr_only:
                raise
            asr_error = f"{type(e).__name__}: {e}"
            print("語音辨識載入失敗（文字解析照常）：" + asr_error, flush=True)
    srv = ThreadingHTTPServer((args.host, args.port), make_handler(model, args.ckpt, asr, asr_error))
    print(f"服務就緒：http://{args.host}:{srv.server_port}（{(model or asr).device}，Laya：{args.ckpt if model else '無'}，"
          f"語音：{asr.model_id if asr else '無'}）", flush=True)
    return srv


if __name__ == "__main__":
    with create_server() as server:
        server.serve_forever()
