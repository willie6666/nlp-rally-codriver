"""一句話 → actions（Laya 版）。server.py 和 eval.py 共用。"""

import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import pre  # noqa: E402
import schema  # noqa: E402

DEFAULT_CKPT = str(Path(__file__).resolve().parent / "ckpt_v2")


class LayaNLU:
    def __init__(self, ckpt=DEFAULT_CKPT, device=None):
        import torch
        import laya

        device = device or ("cuda" if torch.cuda.is_available() else "cpu")
        self.agent = laya.load(ckpt, device=device)
        self.device = device
        self.parse("暖機 100後右90")

    def parse(self, text):
        t0 = time.perf_counter()
        nud = pre.nudge(text)
        if nud:
            return {"actions": nud, "clauses": [], "ms": 0.0}
        intent, text = pre.edit_intent(text)
        if intent in ("clear", "straighten"):
            return {"actions": [{"type": "fix", "fix": intent}], "clauses": [], "ms": 0.0}
        clauses = pre.split(text)
        utt = pre.normalize(text)
        answers, detail = [], []
        for c in clauses:
            r = self.agent.predict(schema.state(c, utt), schema.questions(c))["answers"]
            a = {k: (v["choice"], float(v["answer_confidence"])) for k, v in r.items()}
            answers.append(a)
            detail.append({"text": c.text, "numbers": [n.value for n in c.numbers],
                           "answers": {k: [v[0], round(v[1], 3)] for k, v in a.items()}})
        actions = schema.assemble(clauses, answers)
        if intent == "replace":
            schema.mark_replace(actions)
        return {"actions": actions, "clauses": detail, "ms": round((time.perf_counter() - t0) * 1000, 1)}
