"""評測：規則解析器（Godot 的 NoteParser）vs Laya，整句指令完全正確的比例。

用法：nix-shell --run "python nlu/eval.py"                       人寫的 nlu/testset.tsv
      nix-shell --run "python nlu/eval.py --synthetic data/nlu/dev_utt.jsonl"
      加 --ckpt nlu/ckpt_v2 換模型、--show 印出所有錯的句子

規則解析器的結果用 Godot headless 批次跑（--parsetest --parsefile）。
"""

import argparse
import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "nlu"))
import dsl  # noqa: E402
import schema  # noqa: E402
from nlu import DEFAULT_CKPT, LayaNLU  # noqa: E402


def load_tsv(path):
    cases = []
    for line in open(path):
        if line.startswith("#") or not line.strip():
            continue
        text, gold = line.rstrip("\n").split("\t")
        cases.append((text, dsl.parse(gold)))
    return cases


def load_jsonl(path):
    return [(d["text"], d["gold"]) for d in map(json.loads, open(path))]


def rule_parse(texts):
    with tempfile.TemporaryDirectory() as td:
        inp, out = Path(td) / "in.txt", Path(td) / "out.jsonl"
        inp.write_text("\n".join(texts) + "\n")
        subprocess.run(["godot", "--headless", "--path", str(ROOT), "--", "--parsetest",
                        "--parsefile", str(inp), "--parseout", str(out)],
                       check=True, capture_output=True)
        return [d["actions"] for d in map(json.loads, out.read_text().splitlines())]


def kind_of(gold):
    kinds = {x["note"]["kind"] if x["type"] == "note" else x["type"] for x in gold}
    if len(gold) > 1:
        return "多條"
    return {"corner": "轉彎", "lane": "平移", "pass": "超車", "straight": "直線", "cmd": "速度",
            "fix": "修正", "chat": "閒聊", "ask": "回問"}.get(kinds.pop(), "其他")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--synthetic")
    ap.add_argument("--tsv", default=str(ROOT / "nlu/testset.tsv"), help="人寫的評測句（預設 testset.tsv；難的：testset_hard.tsv）")
    ap.add_argument("--ckpt", default=DEFAULT_CKPT)
    ap.add_argument("--show", action="store_true")
    args = ap.parse_args()
    cases = load_jsonl(args.synthetic) if args.synthetic else load_tsv(args.tsv)
    texts = [t for t, _ in cases]
    rule = rule_parse(texts)
    model = LayaNLU(args.ckpt)
    laya_out = [model.parse(t) for t in texts]

    by_kind = {}
    ms = []
    wrong = []
    for (text, gold), r, l in zip(cases, rule, laya_out):
        g = schema.canon(gold)
        ok_r = schema.canon(r) == g
        ok_l = schema.canon(l["actions"]) == g
        ms.append(l["ms"])
        k = kind_of(gold)
        s = by_kind.setdefault(k, [0, 0, 0])
        s[0] += 1
        s[1] += ok_r
        s[2] += ok_l
        if not ok_l or not ok_r:
            wrong.append((text, dsl.show(gold), dsl.show(r) if not ok_r else "✓", dsl.show(l["actions"]) if not ok_l else "✓"))

    n = len(cases)
    tot_r = sum(v[1] for v in by_kind.values())
    tot_l = sum(v[2] for v in by_kind.values())
    print(f"| 類型 | 句數 | 規則 | Laya |\n|---|---|---|---|")
    for k, (c, r, l) in sorted(by_kind.items(), key=lambda kv: -kv[1][0]):
        print(f"| {k} | {c} | {r / c:.0%} | {l / c:.0%} |")
    print(f"| **全部** | {n} | **{tot_r / n:.1%}** | **{tot_l / n:.1%}** |")
    ms.sort()
    print(f"\nLaya 延遲（{model.device}）：中位數 {ms[len(ms) // 2]} ms，最慢 {ms[-1]} ms")
    if args.show or not args.synthetic:
        print("\n錯的句子（標準 / 規則 / Laya，✓ = 對）：")
        for w in wrong:
            print("  " + " ｜ ".join(w))


if __name__ == "__main__":
    main()
