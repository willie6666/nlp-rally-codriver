"""用手寫對照句從 v9 繼續微調。沿用 v9 的訓練分組，保留開發集和評測句。"""
import argparse
import json
from pathlib import Path
import random
import shutil
import tempfile

import hand

BASE = Path("nlu/ckpt_v9")


def training_rows():
    files = sorted((hand.HERE / "hand").glob("*.jsonl"))
    extra = hand.HERE / "hand_updates" / "timing.jsonl"
    good, errors = hand.load(files + [extra])
    if errors:
        raise ValueError("\n".join(errors))
    original, added = [], []
    for row in good:
        (added if row[0].startswith(extra.name + ":") else original).append(row)
    if not added:
        raise ValueError("缺少時機對照句")
    train, dev = hand.partition(original, random.Random(0))
    if {hand._norm(d["t"]) for _, d, _ in dev} & {hand._norm(d["t"]) for _, d, _ in added}:
        raise ValueError("新資料和 v9 開發集有重疊")
    rng = random.Random(91)
    # 各類舊題一起複習，避免只學到延後。舊句只抽自 v9 訓練集。
    samples = added + rng.sample(train, 280)
    rng.shuffle(samples)
    for _, _, parsed in samples:
        yield from hand.to_rows(*parsed, rng)


def average_weights(base, tuned, out):
    """保留原本的題目與推論設定，只套用九成的參數更新。"""
    import torch
    from safetensors.torch import load_file, save_file

    weights = load_file(base / "model.safetensors")
    update = load_file(tuned / "model.safetensors")
    if weights.keys() != update.keys():
        raise ValueError("模型參數名稱不一致")
    for name, tensor in weights.items():
        if tensor.is_floating_point():
            weights[name] = torch.lerp(tensor.float(), update[name].float(), 0.9).to(tensor.dtype)
    with tempfile.TemporaryDirectory(dir=out.parent) as tmp:
        result = Path(tmp) / "model"
        shutil.copytree(base, result, ignore=shutil.ignore_patterns(
            "model.safetensors", "train_report.json", "checkpoint_latest"))
        save_file(weights, result / "model.safetensors")
        shutil.copyfile(tuned / "train_report.json", result / "before_average_report.json")
        result.rename(out)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="nlu/ckpt_v91")
    ap.add_argument("--data-only", action="store_true")
    args = ap.parse_args()
    path = Path("data/nlu/train_v91.jsonl")
    path.parent.mkdir(parents=True, exist_ok=True)
    rows = list(training_rows())
    path.write_text("".join(json.dumps(row, ensure_ascii=False) + "\n" for row in rows))
    print(f"{len(rows)} 列、{sum(len(r['expected']) for r in rows)} 題 → {path}")
    if args.data_only:
        return
    out = Path(args.out)
    if out.exists():
        ap.error(f"{out} 已存在，請用 --out 指定新目錄")
    out.parent.mkdir(parents=True, exist_ok=True)
    from laya.train import TrainConfig, finetune
    cfg = TrainConfig(epochs=3, micro_batch=32, grad_accum=2, gradient_checkpointing=True,
                      encoder_lr=1e-5, head_lr=3e-5, log_every=50)
    with tempfile.TemporaryDirectory(dir=out.parent) as tmp:
        finetune(str(path), str(BASE), tmp, cfg)
        average_weights(BASE, Path(tmp), out)
    print(f"完成權重平均 → {out}")


if __name__ == "__main__":
    main()
