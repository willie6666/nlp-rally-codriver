"""載入並驗證 eval/cases/*.jsonl。直接執行會印出統計：python3 dataset.py"""

import json
import sys
from collections import Counter
from pathlib import Path

HERE = Path(__file__).resolve().parent
ACTIONS = json.loads((HERE / "actions.json").read_text())
ACTION_IDS = [a["id"] for a in ACTIONS]
URGENCY = [
    {"id": "low", "zh": "不急，可以從容處理", "en": "Not urgent; the driver can respond calmly"},
    {"id": "mid", "zh": "應該在幾秒內處理", "en": "Should be handled within a few seconds"},
    {"id": "high", "zh": "必須立刻處理，危險迫在眉睫", "en": "Must act immediately; danger is imminent"},
]
DEFAULTS = {"lane": "中間車道（共三線）", "ahead": "淨空", "sig": "無"}
REQUIRED = ("id", "u", "v", "gold", "urg")
OPTIONAL = ("lane", "ahead", "sig", "nav", "note")

INSTRUCTIONS = {
    "action": {
        "zh": "你是坐在駕駛座的新手駕駛，副駕的教練剛剛說了上面那句話（可能有語音辨識錯字、台語或中英夾雜）。根據教練的話和目前車況，選出你接下來最應該做的一個駕駛動作。",
        "en": "You are a novice driver. The instructor in the passenger seat just said the utterance above (in Chinese; it may contain speech-recognition errors, Taiwanese Hokkien, or English words). Based on the utterance and the current driving situation, choose the single driving action you should take next.",
    },
    "urgency": {
        "zh": "根據教練的話和目前車況，判斷這個情況有多急迫。",
        "en": "Based on the instructor's utterance and the current driving situation, how urgent is it for the driver to respond?",
    },
}


def state_text(case):
    c = {**DEFAULTS, **case}
    lines = [
        f"車速：{c['v']} km/h",
        f"車道：{c['lane']}",
        f"前方：{c['ahead']}",
        f"號誌：{c['sig']}",
    ]
    if c.get("nav"):
        lines.append(f"導航：{c['nav']}")
    if c.get("note"):
        lines.append(f"其他：{c['note']}")
    lines.append(f"教練說：「{c['u']}」")
    return "\n".join(lines)


def criteria(task, lang):
    items = ACTIONS if task == "action" else URGENCY
    return [{"id": a["id"], "description": a[lang]} for a in items]


def load(path=HERE / "cases"):
    cases, errors = [], []
    for f in sorted(Path(path).glob("*.jsonl")):
        for n, line in enumerate(f.read_text().splitlines(), 1):
            if not line.strip():
                continue
            try:
                c = json.loads(line)
            except json.JSONDecodeError as e:
                errors.append(f"{f.name}:{n} JSON 錯誤：{e}")
                continue
            for k in REQUIRED:
                if k not in c:
                    errors.append(f"{f.name}:{n} 缺少 {k}")
            unknown = set(c) - set(REQUIRED) - set(OPTIONAL)
            if unknown:
                errors.append(f"{f.name}:{n} 未知欄位 {sorted(unknown)}")
            bad = [g for g in c.get("gold", []) if g not in ACTION_IDS]
            if bad or not c.get("gold"):
                errors.append(f"{f.name}:{n} gold 不合法：{c.get('gold')}")
            if c.get("urg") not in ("low", "mid", "high"):
                errors.append(f"{f.name}:{n} urg 不合法：{c.get('urg')}")
            c["cat"] = c.get("id", "??")[:2]
            cases.append(c)
    ids = Counter(c.get("id") for c in cases)
    errors += [f"重複的 id：{i}" for i, k in ids.items() if k > 1]
    return cases, errors


if __name__ == "__main__":
    cases, errors = load()
    print(f"共 {len(cases)} 題")
    print("類別：", dict(Counter(c["cat"] for c in cases)))
    print("最佳答案分布：", dict(Counter(c["gold"][0] for c in cases).most_common()))
    print("急迫程度：", dict(Counter(c["urg"] for c in cases)))
    print("多個可接受答案：", sum(len(c["gold"]) > 1 for c in cases), "題")
    if errors:
        print("\n".join(errors))
        sys.exit(1)
    print("驗證通過")
