"""語音 → 文字（Qwen3-ASR 0.6B，transformers 內建版）＋ 簡轉台灣繁體（OpenCC s2twp）。

模型輸出是簡體，叫它用繁體也沒用，所以一律轉一次再給 Laya（Laya 是用繁體資料訓練的）。
server.py 的 POST /asr 用它；也可以單獨跑：

  python nlu/asr.py some.wav
"""

import io
import sys
import time

DEFAULT_MODEL = "Qwen/Qwen3-ASR-0.6B-hf"
SR = 16000
# 詞彙提示（放在 system prompt）。預設不用：沒講話（只有雜音）時模型會把整串詞彙唸出來。
VOCAB = "詞彙：左轉、右轉、急彎、緩彎、髮夾彎、直角、收緊、放寬、別切、靠左、靠右、超車、煞車、打直、遠一點、近一點"
# 沒講話時模型會輸出這種語助詞：當成沒聽到
FILLER = set("嗯恩啊阿呃額喔哦唔嘛")


class ASR:
    def __init__(self, model_id=DEFAULT_MODEL, device=None, prompt=None):
        import opencc
        import torch
        from transformers import AutoProcessor, Qwen3ASRForConditionalGeneration

        self.device = device or ("cuda" if torch.cuda.is_available() else "cpu")
        self.dtype = torch.bfloat16 if self.device == "cuda" else torch.float32
        self.proc = AutoProcessor.from_pretrained(model_id)
        self.model = Qwen3ASRForConditionalGeneration.from_pretrained(model_id, dtype=self.dtype).to(self.device).eval()
        self.cc = opencc.OpenCC("s2twp")
        self.prompt = prompt
        self.model_id = model_id
        import numpy as np
        self.transcribe(np.zeros(SR // 2, dtype=np.float32))  # 暖機（第一次會慢好幾倍）

    def transcribe(self, audio):
        """audio：16 kHz 單聲道 float32 numpy。回傳 (繁體文字, 原始輸出, 毫秒)；沒聽到話時文字是空的。"""
        import torch

        t0 = time.perf_counter()
        inp = self.proc.apply_transcription_request(audio=audio, language="Chinese", prompt=self.prompt)
        inp = inp.to(self.device, self.dtype)
        with torch.inference_mode():
            # 一秒最多講五六個字：輸出長度跟著音檔長度，免得雜音時一直編下去
            limit = min(64, 8 + int(len(audio) / SR * 8))
            out = self.model.generate(**inp, max_new_tokens=limit, do_sample=False)
        raw = self.proc.decode(out[:, inp["input_ids"].shape[1]:], return_format="transcription_only")[0].strip()
        text = self.cc.convert(raw)
        if is_filler(text):
            text = ""
        return text, raw, round((time.perf_counter() - t0) * 1000, 1)

    def transcribe_wav(self, data: bytes):
        """WAV 檔的位元組（任何取樣率、聲道）→ transcribe()。"""
        return self.transcribe(load_wav(data))


def is_filler(text):
    """只有語助詞和標點（「嗯。」）＝沒講話。"""
    core = [c for c in text if c.isalnum()]
    return all(c in FILLER for c in core)


def load_wav(data: bytes):
    import numpy as np
    import soundfile as sf
    import soxr

    audio, sr = sf.read(io.BytesIO(data), dtype="float32", always_2d=True)
    audio = audio.mean(axis=1)  # 轉單聲道
    if sr != SR:
        audio = soxr.resample(audio, sr, SR)
    return np.ascontiguousarray(audio, dtype=np.float32)


if __name__ == "__main__":
    asr = ASR()
    for path in sys.argv[1:]:
        text, raw, ms = asr.transcribe_wav(open(path, "rb").read())
        print(f"{path}: {text}（原始：{raw}，{ms} ms）")
