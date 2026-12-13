"""一句話 → actions（Laya 版）。server.py 和 eval.py 共用。"""

import sys
import json
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import pre  # noqa: E402
import schema  # noqa: E402

DEFAULT_CKPT = str(Path(__file__).resolve().parent / "ckpt_v92")


class LayaNLU:
    def __init__(self, ckpt=DEFAULT_CKPT, device=None):
        import torch
        import laya

        device = device or ("cuda" if torch.cuda.is_available() else "cpu")
        self.agent = laya.load(ckpt, device=device)
        # 這個模型訓練時每個選擇題有哪些選項：沒學過的選項不要問（例：v8 沒學過 target「0 = 清單裡沒有」）
        qp = Path(ckpt) / "questions.json"
        self.trained = {k: set(q["criteria"]) for k, q in json.loads(qp.read_text()).items()
                        if q.get("type") == "choice"} if qp.exists() else {}
        self.device = device
        self.parse("暖機 100後右90")

    def _known(self, qs):
        out = {}
        for k, q in qs.items():
            opts = self.trained.get(k)
            if opts and q.get("type") == "choice" and not set(q["criteria"]) <= opts:
                keep = {o: d for o, d in q["criteria"].items() if o in opts}
                if keep:
                    q = dict(q, criteria=keep)
            out[k] = q
        return out

    def parse(self, text, asked=None, history=None):
        """asked = 車手剛問的（"dir" 左還是右、"dist" 什麼時候轉），沒有就 None。
        history = 之前講過、還沒做完的指令（PaceNote dict 加 "in"），舊 → 新。"""
        t0 = time.perf_counter()
        utt, _ = pre.read(text)
        cands = pre.candidates(utt)
        cuts = []
        if cands:  # 1. 切句：每個候選切點一題（同一次前向）
            r = self.agent.predict(schema.split_state(utt), schema.split_questions(utt, cands))["answers"]
            cuts = [i for i in cands if float(r[f"cut{i}"]["noul"]) >= 0.5]
        clauses = pre.split_at(utt, cuts)
        answers, detail = [], []
        for c in clauses:
            r = self.agent.predict(schema.state(c, utt, asked, history), self._known(schema.questions(c)))["answers"]
            a = {k: (v["choice"], float(v["answer_confidence"])) for k, v in r.items()}
            answers.append(a)
            detail.append({"text": c.text, "numbers": [n.value for n in c.numbers],
                           "answers": {k: [v[0], round(v[1], 3)] for k, v in a.items()}})
        actions = schema.assemble(clauses, answers)
        return {"actions": actions, "clauses": detail, "cuts": cuts,
                "ms": round((time.perf_counter() - t0) * 1000, 1)}
