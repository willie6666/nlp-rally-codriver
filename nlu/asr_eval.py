"""語音辨識評測：照稿錄的音檔（game/voice_record.gd 錄的）→ 各個辨識模型 → 字錯率、和 Laya 指令對不對。

  nix-shell --run "python nlu/asr_eval.py"                      預設比 Qwen3-ASR 0.6B 和 Breeze-ASR-25
  nix-shell --run "python nlu/asr_eval.py --models Qwen/Qwen3-ASR-0.6B-hf"

指令對不對：唸稿的原文和辨識出來的字各給 Laya 解析一次，兩邊的指令一樣就算對
（所以這裡量的是「辨識錯到會讓車子做錯事」的比例，「向左。」和「向左」不算錯）。
"""

import argparse
import gc
import statistics
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "nlu"))

import pre  # noqa: E402
import schema  # noqa: E402

MODELS = ["Qwen/Qwen3-ASR-0.6B-hf", "MediaTek-Research/Breeze-ASR-25"]


def norm(t):
    """比字用：數字讀成阿拉伯數字、去掉標點和空白。"""
    return "".join(ch for ch in pre._numbers_to_arabic(pre.normalize(t)) if ch.isalnum())


def edit(a, b):
    d = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        prev, d[0] = d[0], i
        for j, cb in enumerate(b, 1):
            prev, d[j] = d[j], min(d[j] + 1, d[j - 1] + 1, prev + (ca != cb))
    return d[-1]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", default=str(ROOT / "data/voice_script"))
    ap.add_argument("--models", nargs="+", default=MODELS)
    ap.add_argument("--no-prompt", action="store_true", help="不加詞彙提示")
    ap.add_argument("--device", default=None, help="cpu／cuda（顯示卡在訓練時用 cpu；毫秒數就不準）")
    args = ap.parse_args()
    d = Path(args.dir)
    rows = [l.split("\t") for l in (d / "truth.tsv").read_text().splitlines() if "\t" in l]
    import asr as A
    import torch

    hyps = {}
    for mid in args.models:
        m = A.ASR(model_id=mid, device=args.device, prompt=None if args.no_prompt else A.VOCAB)
        hyps[mid] = [m.transcribe_wav((d / name).read_bytes()) for name, _ in rows]
        del m
        gc.collect()
        torch.cuda.empty_cache()
    from nlu import LayaNLU

    laya = LayaNLU(device=args.device)
    gold = [schema.canon(laya.parse(t)["actions"]) for _, t in rows]
    print(f"| 模型 | 句數 | 字錯率 | 整句全對 | 指令對 | 中位數 ms |\n|---|---|---|---|---|---|")
    wrong = {}
    for mid, hs in hyps.items():
        errs = chars = exact = cmd = 0
        for (name, truth), (text, raw, ms), g in zip(rows, hs, gold):
            a, b = norm(truth), norm(text)
            e = edit(a, b)
            errs += e
            chars += len(a)
            exact += e == 0
            ok = schema.canon(laya.parse(text)["actions"]) == g if text else False
            cmd += ok
            if not ok:
                wrong.setdefault(name, {"truth": truth})[mid] = text
        n = len(rows)
        print(f"| {mid.split('/')[-1]} | {n} | {errs / max(chars, 1):.1%} | {exact / n:.0%} | {cmd / n:.0%} | "
              f"{statistics.median(h[2] for h in hs):.0f} |")
    print("\n指令錯的句子（原文 ｜ 各模型聽成）：")
    for name, w in sorted(wrong.items()):
        print(f"  {name} {w['truth']} ｜ " + " ｜ ".join(f"{k.split('/')[-1]}: {v or '（沒聽到）'}"
                                                       for k, v in w.items() if k != "truth"))


if __name__ == "__main__":
    main()
