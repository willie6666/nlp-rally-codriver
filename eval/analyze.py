"""彙整 results/*.jsonl，輸出 Markdown 報告。

用法：python3 analyze.py [results 目錄] > results/REPORT.md
"""

import json
import statistics
import sys
from collections import defaultdict
from pathlib import Path

from dataset import load

CATS = ["cl", "co", "im", "em", "sc", "pk", "tw", "sd", "as", "am"]
ORD = {"low": 0, "mid": 1, "high": 2}


def ece(rows, bins=10):
    """Expected Calibration Error：以最高機率當信心，和實際正確率比較。"""
    buckets = defaultdict(list)
    for r in rows:
        conf = r["probs"][r["choice"]]
        buckets[min(int(conf * bins), bins - 1)].append((conf, r["correct"]))
    total = len(rows)
    return sum(
        len(b) / total * abs(statistics.mean(c for c, _ in b) - statistics.mean(k for _, k in b))
        for b in buckets.values()
    )


def pct(x):
    return f"{100 * x:.1f}"


def p90(xs):
    xs = sorted(xs)
    return xs[int(0.9 * (len(xs) - 1))]


def main():
    res_dir = Path(sys.argv[1] if len(sys.argv) > 1 else "results")
    cases = {c["id"]: c for c in load()[0]}
    groups = defaultdict(list)
    order = []
    for f in sorted(res_dir.glob("*.jsonl")):
        for line in f.read_text().splitlines():
            r = json.loads(line)
            key = (r["model"], r["task"], r["lang"])
            if key not in groups:
                order.append(key)
            groups[key].append(r)

    n = len(cases)
    keep_base = sum("keep" in c["gold"] for c in cases.values()) / n
    print("# 評測結果\n")
    print(f"評測集：{n} 題。基準：全部回答 keep 可得 {pct(keep_base)}%；"
          f"急迫程度全部回答 low 可得 {pct(sum(c['urg'] == 'low' for c in cases.values()) / n)}%。\n")

    print("## 動作（12 選 1）\n")
    print("| 模型 | 指令 | 正確% | 最佳答案% | ECE↓ | 答對信心 | 答錯信心 | 該煞有煞% | 誤煞% | 字母機率質量 | 延遲中位數 ms | p90 ms |")
    print("|---|---|---|---|---|---|---|---|---|---|---|---|")
    for key in order:
        model, task, lang = key
        if task != "action":
            continue
        rows = groups[key]
        ok = [r for r in rows if r["correct"]]
        bad = [r for r in rows if not r["correct"]]
        brake_cases = [r for r in rows if "brake_hard" in cases[r["id"]]["gold"]]
        brake_hit = sum(r["choice"] in cases[r["id"]]["gold"] for r in brake_cases) / max(len(brake_cases), 1)
        no_brake = [r for r in rows if "brake_hard" not in cases[r["id"]]["gold"]]
        false_brake = sum(r["choice"] == "brake_hard" for r in no_brake) / max(len(no_brake), 1)
        primary = sum(r["choice"] == cases[r["id"]]["gold"][0] for r in rows) / len(rows)
        ms = [r["server_ms"] for r in rows]
        print(
            f"| {model} | {lang} | **{pct(len(ok) / len(rows))}** | {pct(primary)} | {ece(rows):.3f} "
            f"| {statistics.mean(r['probs'][r['choice']] for r in ok) if ok else 0:.2f} "
            f"| {statistics.mean(r['probs'][r['choice']] for r in bad) if bad else 0:.2f} "
            f"| {pct(brake_hit)} | {pct(false_brake)} "
            f"| {statistics.mean(r['label_mass'] for r in rows):.2f} "
            f"| {statistics.median(ms):.0f} | {p90(ms):.0f} |"
        )

    print("\n## 動作：各類別正確%\n")
    print("| 模型 | 指令 | " + " | ".join(CATS) + " |")
    print("|---|---|" + "---|" * len(CATS))
    for key in order:
        model, task, lang = key
        if task != "action":
            continue
        by = defaultdict(list)
        for r in groups[key]:
            by[r["cat"]].append(r["correct"])
        print(f"| {model} | {lang} | " + " | ".join(
            f"{100 * sum(by[c]) / len(by[c]):.0f}" if by[c] else "-" for c in CATS) + " |")
    print("\n類別：cl 明確、co 口語、im 隱含、em 緊急、sc 責備反諷、pk 稱讚閒聊、tw 台語夾雜、sd 依車況、as 辨識錯字、am 模糊")

    print("\n## 急迫程度（3 選 1）\n")
    print("| 模型 | 完全正確% | 差一級內% | high 召回% | ECE↓ |")
    print("|---|---|---|---|---|")
    for key in order:
        model, task, lang = key
        if task != "urgency":
            continue
        rows = groups[key]
        within = sum(abs(ORD[r["choice"]] - ORD[r["gold"][0]]) <= 1 for r in rows) / len(rows)
        highs = [r for r in rows if r["gold"][0] == "high"]
        high_recall = sum(r["choice"] == "high" for r in highs) / max(len(highs), 1)
        print(f"| {model} | **{pct(sum(r['correct'] for r in rows) / len(rows))}** | {pct(within)} "
              f"| {pct(high_recall)} | {ece(rows):.3f} |")

    print("\n## 所有模型都答錯的題目（動作／英文指令）\n")
    en = [k for k in order if k[1] == "action" and k[2] == "en"]
    wrong_all = [i for i in cases if all(
        not next(r for r in groups[k] if r["id"] == i)["correct"] for k in en)]
    for i in wrong_all:
        c = cases[i]
        picks = ", ".join(f"{k[0]}→{next(r for r in groups[k] if r['id'] == i)['choice']}" for k in en)
        print(f"- `{i}` 「{c['u']}」 標準：{c['gold']}；{picks}")


if __name__ == "__main__":
    main()
