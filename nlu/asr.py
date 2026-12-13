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
# 詞彙提示（放在 system prompt）：32 句真人錄音上，0.6B 加這串比不加少錯 5 句（「網走」→「往左」、「懲罰」→「出發」），
# 和 1.7B 差不多。副作用：沒講話時模型會把整串詞彙唸出來 → 先用音量擋掉沒講話的，再擋「唸詞彙」的輸出。
VOCAB_WORDS = ["往左", "往右", "向左", "向右", "左轉", "右轉", "靠左", "靠右", "公尺後", "度", "一點點", "慢慢",
               "出發", "煞車", "改成", "現在"]
VOCAB = "詞彙：" + "、".join(VOCAB_WORDS)
SPEECH_RATIO = 5.0  # 最大聲的 30 ms 要比背景（第 10 百分位）大這麼多倍才算有講話（真人錄音：沒講 3 倍、有講 ≥ 8 倍）
# 沒講話時模型會輸出這種語助詞：當成沒聽到
FILLER = set("嗯恩啊阿呃額喔哦唔嘛")


class ASR:
    def __init__(self, model_id=DEFAULT_MODEL, device=None, prompt=VOCAB):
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
        if not has_speech(audio):
            return "", "", round((time.perf_counter() - t0) * 1000, 1)
        inp = self.proc.apply_transcription_request(audio=audio, language="Chinese", prompt=self.prompt)
        inp = inp.to(self.device, self.dtype)
        with torch.inference_mode():
            # 一秒最多講五六個字：輸出長度跟著音檔長度，免得雜音時一直編下去
            limit = min(64, 8 + int(len(audio) / SR * 8))
            out = self.model.generate(**inp, max_new_tokens=limit, do_sample=False)
        raw = self.proc.decode(out[:, inp["input_ids"].shape[1]:], return_format="transcription_only")[0].strip()
        text = self.cc.convert(raw)
        if is_filler(text) or (self.prompt and is_echo(text)):
            text = ""
        return text, raw, round((time.perf_counter() - t0) * 1000, 1)

    def transcribe_wav(self, data: bytes):
        """WAV 檔的位元組（任何取樣率、聲道）→ transcribe()。"""
        return self.transcribe(load_wav(data))


def has_speech(audio):
    """音量有沒有起伏：沒講話（只有背景雜音）回傳 False。"""
    import numpy as np

    w = int(SR * 0.03)
    if len(audio) < w * 4:
        return False
    a = np.asarray(audio, dtype=np.float64)
    n = len(a) // w
    rms = np.sqrt((a[: n * w].reshape(n, w) ** 2).mean(axis=1))
    floor = max(np.percentile(rms, 10), 1e-4)
    return rms.max() > SPEECH_RATIO * floor


def is_echo(text):
    """模型把詞彙提示唸出來（「往左、往右、向左…」）：用頓號連著 3 個以上提示詞。"""
    parts = [p.strip("，。！？ ") for p in text.split("、")]
    return sum(p in VOCAB_WORDS for p in parts) >= 3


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
