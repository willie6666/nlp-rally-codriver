"""挑難題：產生一大批合成句，讓目前的模型全部答一遍，只留它答錯或沒把握的句子，再加一些隨機的舊題目。

loss 很快就到 0（產生器的句型模型都會了），再多的同類句子只是浪費時間；
只訓練模型還不會的，訓練量少很多，每一題都有東西可學。

  python nlu/mine.py --ckpt nlu/ckpt_v5 --pool 40000 --seed 51 --out data/nlu/train_v6.jsonl
"""

import argparse
import json
import random
import sys
import time
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gen  # noqa: E402
import pre  # noqa: E402


def make_pool(n, seed, asked_frac=0.25):
    """回傳 [(text, asked, history, rows, gold)]，和 gen.main 同一套抽法。"""
    gen.R.seed(seed)
    pool = []
    while len(pool) < n:
        asked = gen.R.choice(["dir", "dist"]) if gen.R.random() < asked_frac else None
        text, parts, cuts = gen.utterance(asked)
        if not parts:
            continue
        rows = gen.to_rows(text, parts, cuts, asked, gen.HIST)
        if rows is None:
            continue
        pool.append((text, asked, list(gen.HIST), rows, gen.gold_actions(text, parts, cuts)))
    return pool


def _records(model, tok, items, dev, max_len, head_max_len, batch):
    """(logits, target) per item；和 laya.train.calibration_records 一樣，但用 fp16 autocast（快好幾倍）。"""
    import torch
    from laya.common import collate_items
    from laya.train import _forward, encode_item

    model.eval()
    out = []
    with torch.no_grad():
        for start in range(0, len(items), batch):
            chunk = items[start:start + batch]
            b = collate_items([[encode_item(tok, it, max_len, head_max_len) for it in chunk]], tok.pad_token_id)
            logits = _forward(model, b, dev, amp=dev.type == "cuda", detach_encoder=False).cpu().numpy()
            out += [(row[:it["k"]], it["target"]) for row, it in zip(logits, chunk)]
    return out


def score(ckpt, pool, conf, batch):
    """每一句：模型在有關的題目上答錯或信心低於 conf → 難。回傳每句的 (原因, 題目) 或 None。

    用 laya 訓練時評測的批次路徑（一次前向跑 batch 題），比 agent.predict 一題一題快很多。
    信心是沒校準的 softmax（訓練時看到的也是這個）。
    """
    import numpy as np
    from laya.train import items_from_rows, load_checkpoint, resolve_device

    dev = resolve_device("auto")
    model, tok, cfg = load_checkpoint(ckpt)
    model.to(dev)
    max_len, head_max_len = cfg.get("max_len", 512), cfg.get("head_max_len", 192)
    items, owner = [], []
    for si, (_, _, _, rows, _) in enumerate(pool):
        for r in rows:
            its, _ = items_from_rows(tok, [r], max_len, head_max_len)
            keys = [k for k in r["questions"] if k in r["expected"]]
            for it, k in zip(its, keys):
                items.append(it)
                owner.append((si, k))
    # 長度相近的放一起，少 padding
    order = sorted(range(len(items)), key=lambda i: len(items[i]["state_ids"]))
    recs = _records(model, tok, [items[i] for i in order], dev, max_len, head_max_len, batch)
    hard = [None] * len(pool)
    for i, (logits, target) in zip(order, recs):
        si, q = owner[i]
        z = np.asarray(logits, dtype=np.float64)
        p = np.exp(z - z.max())
        p /= p.sum()
        if int(p.argmax()) != int(np.asarray(target).argmax()):
            hard[si] = ("錯", q)
        elif p.max() < conf and hard[si] is None:
            hard[si] = ("沒把握", q)
    return hard


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ckpt", required=True)
    ap.add_argument("--pool", type=int, default=40000)
    ap.add_argument("--seed", type=int, default=51)
    ap.add_argument("--conf", type=float, default=0.9, help="信心低於這個也算難")
    ap.add_argument("--replay", type=int, default=2000, help="另外隨機留多少句不難的（避免忘記）")
    ap.add_argument("--batch", type=int, default=64)
    ap.add_argument("--out", required=True)
    ap.add_argument("--hard-out", help="難句整句存起來看（含標準答案）")
    args = ap.parse_args()

    t0 = time.time()
    pool = make_pool(args.pool, args.seed)
    conflicts = gen.find_conflicts([r for p in pool for r in p[3]])
    print(f"產生 {len(pool)} 句（{time.time() - t0:.0f} 秒），標籤矛盾 {len(conflicts)} 組")

    t0 = time.time()
    hard = score(args.ckpt, pool, args.conf, args.batch)
    print(f"模型答完（{time.time() - t0:.0f} 秒）")

    hard_idx = [i for i, h in enumerate(hard) if h]
    easy_idx = [i for i, h in enumerate(hard) if not h]
    rng = random.Random(args.seed)
    replay = rng.sample(easy_idx, min(args.replay, len(easy_idx)))
    keep = sorted(hard_idx + replay)
    print(f"難的 {len(hard_idx)} 句（{len(hard_idx) / len(pool):.1%}）＋ 隨機舊題 {len(replay)} 句 = {len(keep)} 句")
    why = Counter(h for h in hard if h)
    print("難在哪一題：", ", ".join(f"{r}{k} {n}" for (r, k), n in why.most_common(12)))
    kinds = Counter(pool[i][3][0]["expected"]["kind"] for i in hard_idx)
    print("難句的第一段種類：", dict(kinds.most_common()))

    rng.shuffle(keep)
    n_rows = 0
    with open(args.out, "w") as f:
        for i in keep:
            for r in pool[i][3]:
                f.write(json.dumps(r, ensure_ascii=False) + "\n")
                n_rows += 1
    print(f"寫入 {args.out}：{n_rows} 段")
    if args.hard_out:
        with open(args.hard_out, "w") as f:
            for i in hard_idx:
                text, asked, hist, _, gold = pool[i]
                f.write(json.dumps({"text": text, "asked": asked, "history": hist, "gold": gold,
                                    "why": list(hard[i])}, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
