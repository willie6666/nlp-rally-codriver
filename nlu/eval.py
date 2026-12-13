"""評測：Laya 整句指令完全正確的比例（可以拿兩個版本比較）。

用法：nix-shell --run "python nlu/eval.py"                       人寫的 nlu/testset.tsv
      nix-shell --run "python nlu/eval.py --jsonl data/nlu/dev_hand.jsonl"
      nix-shell --run "python nlu/eval.py --all --ckpt nlu/ckpt_v9 --vs nlu/ckpt_v81"
      加 --ckpt nlu/ckpt_v2 換模型、--vs nlu/ckpt_v6 多一欄舊版本、--show 印出所有錯的句子
"""

import argparse
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "nlu"))
import dsl  # noqa: E402
import schema  # noqa: E402
from nlu import DEFAULT_CKPT, LayaNLU  # noqa: E402


def load_tsv(path):
    cases = []
    for line in Path(path).read_text().splitlines():
        if line.startswith("#") or not line.strip():
            continue
        cols = line.split("\t")
        cases.append((cols[0], dsl.parse(cols[1]), cols[2] if len(cols) > 2 and cols[2] else None,
                      dsl.history(cols[3]) if len(cols) > 3 else []))
    return cases


def load_jsonl(path):
    with open(path) as f:
        return [(d["text"], d["gold"], d.get("asked"), d.get("history", [])) for d in map(json.loads, f)]


def kind_of(gold):
    kinds = {x["note"]["kind"] if x["type"] == "note" else x["type"] for x in gold}
    if len(kinds) == 1 and "fix" in kinds:
        return "修正"
    if len(gold) > 1:
        return "多條"
    return {"corner": "轉彎", "lane": "平移", "pass": "超車", "straight": "直線", "cmd": "速度",
            "fix": "修正", "chat": "閒聊", "ask": "回問", "answer": "回答"}.get(kinds.pop(), "其他")


def main():
    ap = argparse.ArgumentParser()
    source = ap.add_mutually_exclusive_group()
    source.add_argument("--jsonl", "--synthetic", help="整句＋標準答案的 JSONL 檔")
    source.add_argument("--tsv", default=str(ROOT / "nlu/testset.tsv"), help="人寫的評測句（預設 testset.tsv；難的：testset_hard.tsv）")
    source.add_argument("--all", action="store_true", help="一次跑完所有 testset*.tsv，各模型只載入一次")
    ap.add_argument("--ckpt", default=DEFAULT_CKPT)
    ap.add_argument("--vs", help="另一個版本（例如 nlu/ckpt_v6），多一欄比較")
    ap.add_argument("--show", action="store_true")
    args = ap.parse_args()
    if args.all:
        datasets = {p.stem: load_tsv(p) for p in sorted((ROOT / "nlu").glob("testset*.tsv"))}
    else:
        datasets = {"": load_jsonl(args.jsonl) if args.jsonl else load_tsv(args.tsv)}
    if not datasets or not all(datasets.values()):
        ap.error("評測集沒有句子")
    cases = [(name, case) for name, group in datasets.items() for case in group]
    names = [Path(args.vs).name, Path(args.ckpt).name] if args.vs else [Path(args.ckpt).name]
    outs = []
    for ck in ([args.vs] if args.vs else []) + [args.ckpt]:
        model = LayaNLU(ck)
        outs.append([model.parse(t, a, h) for _, (t, _, a, h) in cases])
        del model
    by_kind = {}
    wrong = []
    for i, (name, (text, gold, asked, hist)) in enumerate(cases):
        g = schema.canon(gold)
        oks = [schema.canon(o[i]["actions"]) == g for o in outs]
        s = by_kind.setdefault(name or kind_of(gold), [0] + [0] * len(outs))
        s[0] += 1
        for j, ok in enumerate(oks):
            s[j + 1] += ok
        if not all(oks):
            ctx = (f"（車手問 {asked}）" if asked else "") + (f"（之前：{schema.history_text(hist)}）" if hist else "")
            label = f"[{name}] " if name else ""
            wrong.append([label + text + ctx, dsl.show(gold)] + [("✓" if ok else dsl.show(o[i]["actions"])) for o, ok in zip(outs, oks)])
    n = len(cases)
    heading = "評測集" if args.all else "類型"
    print(f"| {heading} | 句數 | " + " | ".join(names) + " |\n|---|---|" + "---|" * len(names))
    for k, v in sorted(by_kind.items(), key=lambda kv: -kv[1][0]):
        print(f"| {k} | {v[0]} | " + " | ".join(f"{x / v[0]:.1%}" for x in v[1:]) + " |")
    tots = [sum(v[j + 1] for v in by_kind.values()) for j in range(len(outs))]
    print(f"| **全部** | {n} | " + " | ".join(f"**{t / n:.1%}**" for t in tots) + " |")
    ms = sorted(o["ms"] for o in outs[-1])
    print(f"\n{names[-1]} 延遲：中位數 {ms[len(ms) // 2]} ms，最慢 {ms[-1]} ms")
    if args.show or not (args.jsonl or args.all):
        print("\n錯的句子（標準 / " + " / ".join(names) + "，✓ = 對）：")
        for w in wrong:
            print("  " + " ｜ ".join(w))


if __name__ == "__main__":
    main()
