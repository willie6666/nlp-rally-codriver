"""對一個 llama-server 端點跑完整評測集，逐題寫入 JSONL。

用法：python3 run_eval.py --name apus4b --url http://127.0.0.1:8090 --fmt apus --out results/
任務：action（12 選 1，中文與英文指令各一次）、urgency（3 選 1，英文指令）。
"""

import argparse
import json
import time
from pathlib import Path

from dataset import INSTRUCTIONS, criteria, load, state_text
from sysone import decide

RUNS = (("action", "zh"), ("action", "en"), ("urgency", "en"))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--name", required=True)
    ap.add_argument("--url", required=True)
    ap.add_argument("--fmt", default="apus")
    ap.add_argument("--out", default="results")
    ap.add_argument("--limit", type=int, default=0, help="只跑前 N 題（除錯用）")
    args = ap.parse_args()

    cases, errors = load()
    if errors:
        raise SystemExit("\n".join(errors))
    if args.limit:
        cases = cases[: args.limit]
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    path = out / f"{args.name}.jsonl"

    with path.open("w") as f:
        for task, lang in RUNS:
            crit = criteria(task, lang)
            instr = INSTRUCTIONS[task][lang]
            decide(args.url, state_text(cases[0]), instr, crit, fmt=args.fmt)  # 暖機
            t0, n_ok = time.time(), 0
            for case in cases:
                r = decide(args.url, state_text(case), instr, crit, fmt=args.fmt)
                ok = r["choice"] in case["gold"] if task == "action" else r["choice"] == case["urg"]
                n_ok += ok
                f.write(json.dumps({
                    "model": args.name, "fmt": args.fmt, "task": task, "lang": lang,
                    "id": case["id"], "cat": case["cat"], "gold": case["gold"] if task == "action" else [case["urg"]],
                    "choice": r["choice"], "correct": ok, "probs": r["probabilities"],
                    "complete": r["complete"], "label_mass": r["label_mass"],
                    "server_ms": r["server_ms"], "latency_ms": r["latency_ms"],
                    "prompt_tokens": r["prompt_tokens"],
                }, ensure_ascii=False) + "\n")
                f.flush()
            print(f"[{args.name}] {task}/{lang}: {n_ok}/{len(cases)} "
                  f"({time.time() - t0:.0f}s)", flush=True)


if __name__ == "__main__":
    main()
