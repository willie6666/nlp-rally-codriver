"""比較 prompt 順序與前綴 checkpoint 對準確度與延遲的影響。

模式：
  state_first         APUS/OpenJev 訓練格式（車況在前），每次都得整段重算
  state_last          固定任務在前、車況在後，但沒有預熱前綴
  state_last+prime    先送固定前綴建立 checkpoint，之後只算車況那段

用法：python3 order_test.py name=http://127.0.0.1:8080 ...（建議先重啟 server 清空快取）
"""

import statistics
import sys

from smoke import ACTIONS, CASES, INSTRUCTIONS, state_text
from sysone import decide, prime

SLOT = 0
MODES = (("state_first", "apus", False), ("state_last", "apus_state_last", False),
         ("state_last+prime", "apus_state_last", True))


def main():
    endpoints = dict(arg.split("=", 1) for arg in sys.argv[1:])
    criteria = [{"id": a["id"], "description": a["en"]} for a in ACTIONS]
    instr = INSTRUCTIONS["en"]
    print(f"{'模型/模式':<24}{'正確':>6}{'中位數ms':>10}{'中位數tok':>10}{'正確答案平均p':>14}")
    for name, url in endpoints.items():
        for label, fmt, do_prime in MODES:
            if do_prime:
                prime(url, instr, criteria, id_slot=SLOT)
            correct, ms, tok, p_ok = 0, [], [], []
            for case in CASES:
                r = decide(url, state_text(case), instr, criteria, fmt=fmt, id_slot=SLOT)
                ok = r["choice"] in case["gold"]
                correct += ok
                ms.append(r["server_ms"])
                tok.append(r["prompt_tokens"])
                if ok:
                    p_ok.append(r["probabilities"][r["choice"]])
            print(
                f"{name + '/' + label:<24}{correct:>4}/{len(CASES)}"
                f"{statistics.median(ms):>10.0f}{statistics.median(tok):>10.0f}"
                f"{statistics.mean(p_ok):>14.2f}"
            )


if __name__ == "__main__":
    main()
