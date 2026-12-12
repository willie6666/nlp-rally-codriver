"""煙霧測試：幾句中文駕駛指令，比較多個 llama-server 端點的選擇、機率與延遲。

用法：python3 smoke.py name=http://127.0.0.1:8080 name2=http://127.0.0.1:8081
"""

import json
import statistics
import sys
from pathlib import Path

from sysone import decide

HERE = Path(__file__).resolve().parent
ACTIONS = json.loads((HERE / "actions.json").read_text())
CASES = json.loads((HERE / "smoke_cases.json").read_text())

INSTRUCTIONS = {
    "zh": "你是坐在駕駛座的新手駕駛，副駕的教練剛剛對你說了上面那句話。根據教練的話和目前車況，選出你接下來最應該做的一個駕駛動作。",
    "en": "You are a novice driver. The instructor in the passenger seat just said the utterance above (in Chinese). Based on the utterance and the current driving situation, choose the single driving action you should take next.",
}


def state_text(case):
    s = case["state"]
    return (
        f"車速：{s['speed_kmh']} km/h\n"
        f"車道：{s['lane']}\n"
        f"前方：{s['ahead']}\n"
        f"號誌：{s['signal']}\n"
        f"教練說：「{case['utterance']}」"
    )


def main():
    endpoints = dict(arg.split("=", 1) for arg in sys.argv[1:])
    summary = {}
    for name, url in endpoints.items():
        for lang in ("zh", "en"):
            criteria = [{"id": a["id"], "description": a[lang]} for a in ACTIONS]
            decide(url, state_text(CASES[0]), INSTRUCTIONS[lang], criteria)  # 暖機
            rows, correct, lat = [], 0, []
            for case in CASES:
                r = decide(url, state_text(case), INSTRUCTIONS[lang], criteria)
                ok = r["choice"] in case["gold"]
                correct += ok
                lat.append(r["server_ms"])
                top = sorted(r["probabilities"].items(), key=lambda kv: -kv[1])[:3]
                rows.append(
                    f"  {'✓' if ok else '✗'} {case['utterance'][:16]:<16} → {r['choice']:<12}"
                    f" p={r['probabilities'][r['choice']]:.2f}"
                    f"  top3={[(k, round(v, 2)) for k, v in top]}"
                    f"  {r['server_ms']:.0f}ms/{r['prompt_tokens']}tok"
                    f"{'' if r['complete'] else '  [分布不完整]'}"
                )
            key = f"{name}/{lang}"
            summary[key] = (correct, len(CASES), statistics.median(lat))
            print(f"\n=== {key}: {correct}/{len(CASES)} 正確，伺服器延遲中位數 {statistics.median(lat):.0f} ms")
            print("\n".join(rows))
    print("\n=== 總結")
    for key, (c, n, med) in summary.items():
        print(f"  {key:<20} {c}/{n}  中位數 {med:.0f} ms")


if __name__ == "__main__":
    main()
