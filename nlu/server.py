"""本機 HTTP 服務：遊戲把玩家的話送過來，回傳 actions。只用標準庫 + laya。

用法：nix-shell --run "python nlu/server.py"           （預設 127.0.0.1:8765、nlu/ckpt_v91）
      python nlu/server.py --ckpt nlu/ckpt_v81 --port 8765 --device cpu

POST /parse  {"text": "100後右90", "asked": null|"dir"|"dist", "history": [PaceNote dict + "in", ...]}
  → {"actions": [...], "clauses": [每個子句的各題答案與信心], "ms": 12.3}
POST /asr    {"wav_b64": "<WAV 檔 base64>"}（按住 V 說話）
  → {"text": "右轉九十"（台灣繁體）, "raw": 模型原始輸出（簡體）, "ms": 150.0}
GET  /health → {"ok": true, "ckpt": ..., "device": ..., "asr": 模型名稱或 null}
"""

import argparse
import base64
import json
import os
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from nlu import DEFAULT_CKPT, LayaNLU

LOCK = threading.Lock()  # 一次只跑一句（GPU 上本來就很快）


def make_handler(model, ckpt, asr=None, asr_error=""):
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
                self._send(200, {"ok": True, "ckpt": ckpt, "device": model.device,
                                 "asr": asr.model_id if asr else None, "asr_error": asr_error})
            else:
                self._send(404, {"error": "not found"})

        def _asr(self):
            if asr is None:
                self._send(503, {"error": "語音辨識沒有載入：" + (asr_error or "用了 --no-asr")})
                return
            try:
                n = int(self.headers.get("Content-Length", 0))
                if n > 8 * 1024 * 1024:
                    raise ValueError("太大")
                data = base64.b64decode(json.loads(self.rfile.read(n))["wav_b64"])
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
    ap.add_argument("--no-asr", action="store_true", help="不載入語音辨識（省 1.5 GB 顯示卡記憶體）")
    ap.add_argument("--asr-model", default=None,
                    help="語音辨識模型（預設 Qwen/Qwen3-ASR-0.6B-hf；也可以 MediaTek-Research/Breeze-ASR-25）")
    ap.add_argument("--parent-pid", type=int, help="這個程式結束時服務也跟著結束（遊戲自動啟動時用）")
    args = ap.parse_args()
    if args.parent_pid:
        threading.Thread(target=_watch_parent, args=(args.parent_pid,), daemon=True).start()
    model = LayaNLU(args.ckpt, args.device)
    asr, asr_error = None, ""
    if not args.no_asr:
        try:
            from asr import ASR, DEFAULT_MODEL
            asr = ASR(model_id=args.asr_model or DEFAULT_MODEL, device=args.device)
        except Exception as e:  # 沒裝 opencc／soundfile、下載失敗…：文字解析照常
            asr_error = f"{type(e).__name__}: {e}"
            print("語音辨識載入失敗（文字解析照常）：" + asr_error, flush=True)
    srv = ThreadingHTTPServer((args.host, args.port), make_handler(model, args.ckpt, asr, asr_error))
    print(f"NLU 服務就緒：http://{args.host}:{args.port}（{args.ckpt}，{model.device}，"
          f"語音：{asr.model_id if asr else '無'}）", flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
