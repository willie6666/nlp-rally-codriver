"""語音 → 文字 ＋ 轉台灣繁體（OpenCC s2twp）。兩種模型可選：

  Qwen/Qwen3-ASR-0.6B-hf（預設，約 1.5 GB 顯示卡記憶體、一句 ~0.25 s）：輸出簡體，一律轉繁體
  MediaTek-Research/Breeze-ASR-25（Whisper-large-v2 台灣華語版，約 3.1 GB、一句 ~0.45 s）

server.py 的 POST /asr 用它（--asr-model 換模型）；也可以單獨跑：

  python nlu/asr.py [--model ...] some.wav
"""

import io
import sys
import time
from pathlib import Path

DEFAULT_MODEL = "Qwen/Qwen3-ASR-0.6B-hf"
# 專案裡有離線副本（例如隨身碟版的 models/Qwen3-ASR-0.6B-hf）就用它，不用上網下載
_LOCAL = Path(__file__).resolve().parent.parent / "models" / "Qwen3-ASR-0.6B-hf"
if (_LOCAL / "model.safetensors").exists():
    DEFAULT_MODEL = str(_LOCAL)
SR = 16000
# 詞彙提示（Qwen 放在 system prompt、Whisper 放在 prompt_ids）：32 句真人錄音上，0.6B 加提示比不加少錯 5 句
# （「網走」→「往左」、「懲罰」→「出發」），和 1.7B 差不多。「一百後」「九十度」兩種都放（不偏向「後」或「度」），
# 67 句上把「想要更多」→「向右更多」、「身在上右」→「現在向右」。
# 副作用：沒講話時模型會把整串詞彙唸出來 → 先用音量擋掉沒講話的，再擋「唸詞彙」的輸出。
# 「X 十後」常被聽成「X 十度」：提示裡「度」的詞只留一個、「後」多兩個（五十後、八十後）。
# 30 句照稿錄音整句對 23 → 24（「四十後靠右」），真的講「度」的 3 句還是「度」；14 句遊戲裡「五十後…」被聽成「度」5 → 1 句。
# 注意：是在同一批錄音上比較的，偏樂觀。
VOCAB_WORDS = ["向左", "向右", "往左", "往右", "左轉", "右轉", "靠左", "靠右", "一百後", "五十後", "八十後", "九十度", "公尺後",
               "一點點", "多一點", "少一點", "出發", "煞車", "改成", "現在", "好", "夠了", "暫時", "回來", "超車"]
VOCAB = "詞彙：" + "、".join(VOCAB_WORDS)
SPEECH_RATIO = 5.0  # 最大聲的 30 ms 要比背景（第 10 百分位）大這麼多倍才算有講話（真人錄音：沒講 3 倍、有講 ≥ 8 倍）
# 沒講話時模型會輸出這種語助詞：當成沒聽到
FILLER = set("嗯恩啊阿呃額喔哦唔嘛")


class ASR:
    def __init__(self, model_id=DEFAULT_MODEL, device=None, prompt=VOCAB):
        import opencc
        import torch
        self.device = device or ("cuda" if torch.cuda.is_available() else "cpu")
        self.whisper = "whisper" in model_id.lower() or "breeze" in model_id.lower()
        if self.whisper:
            from transformers import WhisperForConditionalGeneration, WhisperProcessor

            self.dtype = torch.float16 if self.device == "cuda" else torch.float32
            self.proc = WhisperProcessor.from_pretrained(model_id)
            self.model = WhisperForConditionalGeneration.from_pretrained(model_id, dtype=self.dtype).to(self.device).eval()
        else:
            from transformers import AutoProcessor, Qwen3ASRForConditionalGeneration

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
        # 一秒最多講五六個字：輸出長度跟著音檔長度，免得雜音時一直編下去
        limit = min(64, 8 + int(len(audio) / SR * 8))
        if self.whisper:
            raw = self._whisper(audio, limit)
        else:
            inp = self.proc.apply_transcription_request(audio=audio, language="Chinese", prompt=self.prompt)
            inp = inp.to(self.device, self.dtype)
            with torch.inference_mode():
                out = self.model.generate(**inp, max_new_tokens=limit, do_sample=False)
            raw = self.proc.decode(out[:, inp["input_ids"].shape[1]:], return_format="transcription_only")[0].strip()
        text = self.cc.convert(raw)
        if is_filler(text) or (self.prompt and is_echo(text)):
            text = ""
        return text, raw, round((time.perf_counter() - t0) * 1000, 1)

    def _whisper(self, audio, limit):
        import torch

        feats = self.proc(audio, sampling_rate=SR, return_tensors="pt").input_features.to(self.device, self.dtype)
        kw = {"language": "zh", "task": "transcribe", "max_new_tokens": limit}
        if self.prompt:
            p = self.prompt.removeprefix("詞彙：")
            kw["prompt_ids"] = torch.tensor(self.proc.get_prompt_ids(p)).to(self.device)
        with torch.inference_mode():
            out = self.model.generate(feats, **kw)
        text = self.proc.batch_decode(out, skip_special_tokens=True)[0]
        if self.prompt and p in text:
            text = text.split(p, 1)[1]  # 有些版本會把提示一起解碼出來
        return text.strip()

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
    import argparse

    ap = argparse.ArgumentParser()
    ap.add_argument("--model", default=DEFAULT_MODEL)
    ap.add_argument("wavs", nargs="+")
    args = ap.parse_args()
    asr = ASR(model_id=args.model)
    for path in args.wavs:
        text, raw, ms = asr.transcribe_wav(open(path, "rb").read())
        print(f"{path}: {text}（原始：{raw}，{ms} ms）")
