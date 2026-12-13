"""Laya 要回答的題目，以及把每個子句的答案組回遊戲指令（actions）。

兩步：
  1. 切句：整句話每個字和字之間問一題「這裡要不要切開」（noul，split_questions），切成子句。
  2. 每個子句問同一組選擇題（一次前向全部答完）；子句裡每個數字各問一題「這個數字是什麼」。
數字本身由 pre.py 讀（抄寫，不是理解），模型只挑它的角色，所以不會讀錯數字。

actions 是遊戲端 Driver.apply() 吃的格式（JSON 版），遊戲端用 PaceNote.from_dict 轉回來：
  {"type": "note", "note": {kind, dir, angle, angle_given, mods, dist, amount, after_prev, temp}}
                                           ← temp：暫時平移（「暫時靠左」），開一段自己回來
  {"type": "cmd", "cmd": brake_hard|stop|slow|go}
  {"type": "fix", "fix": cancel|flip|tighter|looser|earlier|later|straighten|clear|back}
  {"type": "answer", "dir"?, "dist"?}     ← 回答車手剛問的（「右」「現在」「前面」）
  note 的 dir = 0                          ← 方向沒講或模型不確定：車手回問「左還是右？」
  note 的 replace = true                   ← 「改成右40」：取代上一條
  {"type": "chat"}

車手剛問了什麼（左還是右？／什麼時候轉？）放在 state 裡，模型自己判斷這句是回答還是新的指令。
之前講過、還沒做完的指令（最多 3 條，（1）= 最近的）也放在 state 裡：修正／取消／改成 要改哪一條由模型挑
（「不要向右急轉好了」→ 取消清單裡那條右 90），結果放在 fix 和 note 的 target（1 = 最近的，預設）。
"""

MAX_NUMBERS = 3

KIND = {
    "corner": "轉彎：往左或右轉幾度",
    "lane": "平移車線：靠左、靠右、往旁邊移幾公尺",
    "pass": "超車：從左邊或右邊超過前面的車",
    "straight": "直線：全油門、踩到底",
    "brake": "煞車、急煞",
    "slow": "減速、慢一點、收油",
    "stop": "停車",
    "go": "出發、加速、衝",
    "fix": "修正上一條指令：不是、反了、多一點、少一點、遠一點、近一點、打直、全部取消",
    "answer": "回答車手剛剛問的問題（只講左右或什麼時候，例如「右」「現在」「前面」「100」）",
    "mod": "補充上一條指令：小心、會收緊、會放寬、別切彎",
    "dist": "只講距離，動作在下一段",
    "chat": "閒聊、稱讚、抱怨，或聽不懂",
}
DIR = {"left": "左", "right": "右", "none": "沒講左右"}
ANGLE_WORD = {
    "none": "沒有用詞形容彎多急",
    "10": "方向盤往那邊一點點、一點、一下（很小的修正）",
    "30": "微彎、小彎、很緩、稍微轉一點",
    "45": "緩彎",
    "60": "中彎",
    "90": "直角、急彎",
    "135": "銳角、很急、超急",
    "180": "髮夾彎、迴轉、U 彎、掉頭",
}
LANE_SIZE = {
    "normal": "沒講移多少",
    "small": "一點、一下、一些",
    "big": "多一點、很多、大一點",
    "number": "講了幾公尺",
}
LANE_HOLD = {
    "stay": "移過去就待在那邊（沒說要回來）",
    "temp": "暫時、短暫、先移過去、一陣子、過了再回來：之後自己回到原本的位置",
}
MOD = {
    "none": "沒有補充",
    "tightens": "會收緊、越來越急",
    "opens": "會放寬、越來越緩",
    "dont_cut": "別切、不要切彎",
    "caution": "小心、注意、危險",
}
FIX = {
    "none": "不是修正",
    "cancel": "取消上一條：不是、錯了、算了",
    "flip": "上一條左右相反：反了、另一邊",
    "tighter": "上一條轉多一點、更急：多一點、轉不夠",
    "looser": "上一條轉少一點、比較緩：少一點、轉太多",
    "earlier": "上一條提早、近一點：近一點、早一點",
    "later": "上一條延後、遠一點：遠一點、晚一點",
    "straighten": "打直：停掉正在轉的彎、回正；正在轉的時候說「好／夠了／可以了」也是",
    "clear": "全部取消：不要轉了、改直走、都不要了",
    "back": "平移過去之後回到原本的位置：回來、回去、回原車道、回中間",
}
MANNER = {
    "none": "沒講怎麼轉（照平常）",
    "gentle": "慢慢、輕輕、緩緩地、溫和地：轉得比較柔、弧線比較大",
    "sharp": "快速、用力、重、猛、迅速：轉得比較猛、弧線比較小",
}
FIX_SIZE = {"normal": "一點、一些", "big": "很多"}
WHEN = {
    "none": "沒講什麼時候做",
    "now": "現在、馬上、立刻",
    "ahead": "前面、前方（不遠）",
    "soon": "等一下、待會、再過去（遠一點）",
}
EDIT = {"new": "新的指令", "replace": "改掉上一條：改成、換成、改"}
TARGET = {
    "0": "清單裡沒有這一條（說不要的那個指令不在清單裡，或清單是空的）",
    "1": "清單裡第 1 條（最近說的；沒有特別指哪一條也選這個）",
    "2": "清單裡第 2 條",
    "3": "清單裡第 3 條",
}
TARGETED_FIX = ("cancel", "flip", "tighter", "looser", "earlier", "later")
MAX_HISTORY = 3
ASKED = {None: "（沒有）", "dir": "左還是右？", "dist": "什麼時候轉？"}
WHEN_DIST = {"now": 0.0, "ahead": 50.0, "soon": 100.0}
NUM_ROLE = {
    "dist": "距離：再開幾公尺後才做",
    "angle": "轉彎的角度",
    "meters": "平移幾公尺",
    "other": "其他，不是距離也不是角度",
}

CMD_OF_KIND = {"brake": "brake_hard", "slow": "slow", "stop": "stop", "go": "go"}
ANGLE_DEFAULT = 90
# 沒講數字時的量（遊戲設計，2026-12-14 使用者覺得「一點」幾乎沒動 → 加大；講了數字的照數字）
LANE_AMOUNT = {"normal": 4.5, "small": 3.0, "big": 6.0}
NUDGE_ANGLE = 20  # 「往左轉一點」：模型選的是「一點點」那個選項（鍵是 "10"，改鍵要重新訓練），實際轉這麼多度
ASK_THRESHOLD = 0.6  # 方向的信心低於這個 → 車手回問


def _choice(instr, crit):
    return {"type": "choice", "instructions": instr, "criteria": dict(crit)}


SPLIT_CRIT = {
    "true": "要切開：「｜」前後是不同的兩段（各自是一個指令、一段補充、一段距離，或閒聊）",
    "false": "不切：「｜」前後是同一段話（同一個指令裡的一部分）",
}


def split_state(t):
    return {"整句": t}


def split_questions(t, positions):
    """t = pre.read() 之後的整句；positions = 要問的切點（pre.candidates）。題目 id = cut{位置}。"""
    return {f"cut{i}": {"type": "noul", "instructions": f"「{t[:i]}｜{t[i:]}」：在「｜」這裡切開嗎？",
                        "criteria": dict(SPLIT_CRIT)} for i in positions}


def note_text(n):
    """之前的一條指令 → 給模型看的文字。n = PaceNote 的 dict，另加 "in"：離車子還有幾公尺（<= 0 = 正在做）。"""
    side = "左" if n.get("dir", 0) > 0 else ("右" if n.get("dir", 0) < 0 else "")
    k = n["kind"]
    if k == "corner":
        t = f"{side}轉 {int(n['angle'])} 度" if n.get("angle_given", True) else f"{side}轉"
    elif k == "lane":
        t = ("暫時" if n.get("temp") else "") + f"靠{side} {float(n.get('amount', 3.0)):g} 公尺"
    elif k == "pass":
        t = f"從{side}邊超車"
    else:
        t = "直走"
    d = round(float(n.get("in", 0)))
    return t + ("，正在做" if d <= 0 else f"，還有 {d} 公尺")


def history_text(history):
    """history：之前的指令，舊 → 新。編號 （1）= 最近的。"""
    if not history:
        return "（沒有）"
    recent = list(reversed(history[-MAX_HISTORY:]))
    return "；".join(f"（{i + 1}）{note_text(n)}" for i, n in enumerate(recent))


def state(clause, utterance, asked=None, history=None):
    return {"這段": clause.text, "整句": utterance, "車手剛問": ASKED[asked], "之前的指令": history_text(history)}


def questions(clause):
    q = {
        "kind": _choice("這段話要車手做什麼？", KIND),
        "dir": _choice("往哪一邊？", DIR),
        "angle_word": _choice("用什麼詞形容彎有多急？", ANGLE_WORD),
        "lane_size": _choice("平移車線時，要移多少？", LANE_SIZE),
        "lane_hold": _choice("平移車線是移過去就待著，還是暫時、之後要回來？", LANE_HOLD),
        "mod": _choice("有沒有補充說明？", MOD),
        "fix": _choice("如果是修正上一條，是哪一種？", FIX),
        "fix_size": _choice("修正的幅度？", FIX_SIZE),
        "when": _choice("什麼時候做？", WHEN),
        "edit": _choice("是新的指令，還是改掉上一條？", EDIT),
        "manner": _choice("轉彎或平移的動作要怎麼做？", MANNER),
        "target": _choice("修正、取消或改掉的是「之前的指令」清單裡的哪一條？", TARGET),
    }
    for i, n in enumerate(clause.numbers[:MAX_NUMBERS]):
        q[f"n{i}"] = _choice(f"第 {i + 1} 個數字「{n.value}」在這段話裡是什麼？", NUM_ROLE)
    return q


def relevant(kind, clause):
    """訓練時只對跟這種指令有關的題目給答案（其他題目推論時會問，但不會用到）。"""
    keys = ["kind", "dir", "when"]
    if kind == "corner":
        keys += ["angle_word", "mod", "manner"]
    if kind == "lane":
        keys += ["lane_size", "lane_hold", "manner"]
    if kind in ("corner", "lane", "pass"):
        keys += ["edit", "target"]
    if kind == "mod":
        keys += ["mod", "manner", "lane_hold"]
    if kind == "fix":
        keys += ["fix", "fix_size", "target"]
    keys += [f"n{i}" for i in range(min(len(clause.numbers), MAX_NUMBERS))]
    return keys


def assemble(clauses, answers):
    """answers[i] = {題目: (選項, 機率)}，和 clauses 一一對應。回傳 actions。"""
    out = []
    pending_dist = None
    when = "none"  # 第一條路書的時機：它那段和前面幾段講的（後面的「馬上右轉」不算）
    first_seen = False
    for c, a in zip(clauses, answers):
        kind = a["kind"][0]
        if a["when"][0] != "none" and not first_seen:
            when = a["when"][0]
        if kind in ("corner", "lane", "pass"):
            first_seen = True
        roles = [(n.value, a[f"n{i}"][0]) for i, n in enumerate(c.numbers[:MAX_NUMBERS])]
        dist = next((float(v) for v, r in roles if r == "dist"), None)
        if kind == "fix":
            f = a["fix"][0]
            if f == "none":
                continue  # 判成修正、但說不出哪一種 → 當閒聊
            big = a["fix_size"][0] == "big" and f in ("tighter", "looser", "earlier", "later")
            fx = {"type": "fix", "fix": f}
            if f in TARGETED_FIX:
                fx["target"] = int(a["target"][0])
            out += [dict(fx) for _ in range(2 if big else 1)]
        elif kind == "answer":
            ans = {}
            d, p = a["dir"]
            if d != "none" and p >= ASK_THRESHOLD:
                ans["dir"] = -1 if d == "right" else 1
            if dist is not None:
                ans["dist"] = dist
            elif a["when"][0] in WHEN_DIST:
                ans["dist"] = WHEN_DIST[a["when"][0]]
            if out and out[-1]["type"] == "answer":
                out[-1].update(ans)  # 「右，現在」兩段合成一個回答
            elif ans:
                out.append({"type": "answer", **ans})
        elif kind == "mod":
            last = next((x for x in reversed(out) if x["type"] == "note"), None)
            for m in (a["mod"][0], a.get("manner", ("none",))[0]):
                if last and m != "none" and m not in last["note"]["mods"]:
                    last["note"]["mods"].append(m)
            if last and last["note"]["kind"] == "lane" and a.get("lane_hold", ("stay",))[0] == "temp":
                last["note"]["temp"] = True  # 「先往左靠，等等再回來」
        elif kind == "dist":
            if dist is not None:
                pending_dist = dist
        elif kind in CMD_OF_KIND:
            out.append({"type": "cmd", "cmd": CMD_OF_KIND[kind]})
        elif kind in ("corner", "lane", "pass", "straight"):
            d, p = a["dir"]
            dir_ = -1 if d == "right" else 1
            if kind in ("corner", "lane") and (d == "none" or p < ASK_THRESHOLD):
                dir_ = 0  # 方向沒講或不確定 → 車手會問「左還是右？」（其他已知的先留著）
            note = {"kind": kind, "dir": dir_, "angle": ANGLE_DEFAULT, "angle_given": True, "mods": [],
                    "dist": -1.0, "amount": 0.0, "after_prev": False, "replace": a["edit"][0] == "replace"}
            if note["replace"]:
                note["target"] = int(a["target"][0])
            if kind == "corner":
                ang = next((v for v, r in roles if r == "angle"), None)
                if ang is None and a["angle_word"][0] != "none":
                    ang = NUDGE_ANGLE if a["angle_word"][0] == "10" else int(a["angle_word"][0])
                if ang is None:
                    note["angle_given"] = False
                else:
                    note["angle"] = ang
                if a["mod"][0] != "none":
                    note["mods"].append(a["mod"][0])
            if kind in ("corner", "lane") and a.get("manner", ("none",))[0] != "none":
                note["mods"].append(a["manner"][0])
            if kind == "lane":
                note["temp"] = a.get("lane_hold", ("stay",))[0] == "temp"
                size = a["lane_size"][0]
                meters = next((float(v) for v, r in roles if r == "meters"), None)
                if size == "number" and meters is not None:
                    note["amount"] = meters
                else:
                    note["amount"] = LANE_AMOUNT.get(size, 3.0)
            if dist is None and pending_dist is not None:
                dist, pending_dist = pending_dist, None
            if dist is not None:
                note["dist"] = dist
            if kind == "straight":
                note["dist"] = max(note["dist"], 0.0)
            out.append({"type": "note", "note": note})
    # 句尾剩下的距離（「左45，一百後」）給最後一條沒有距離的轉彎
    if pending_dist is not None:
        for x in reversed(out):
            if x["type"] == "note" and x["note"]["kind"] == "corner":
                if x["note"]["dist"] < 0:
                    x["note"]["dist"] = pending_dist
                break
    # 「不是，改成左45」：取消 + 取代 = 只要取代。「把右90改成左45」切成「把右90改成」（取消第 k 條）+「左45」
    # → 取代第 k 條
    keep = []
    for i, x in enumerate(out):
        if (x["type"] == "fix" and x["fix"] == "cancel" and i + 1 < len(out)
                and out[i + 1]["type"] == "note" and out[i + 1]["note"]["replace"]):
            if x.get("target", 1) != 1:
                out[i + 1]["note"]["target"] = x["target"]
            continue
        keep.append(x)
    out = keep
    # 同一句話裡第二條以後：距離從上一條做完的地方算；沒講距離就是緊接著
    first = True
    for x in out:
        if x["type"] != "note" or x["note"]["kind"] == "straight":
            continue
        n = x["note"]
        if first:
            first = False
            # 沒講時機 = 現在（大部分人這樣想）；「前面右轉」= 50、「等一下右轉」= 100。
            # 「改成右40」（轉彎）沒講距離：沿用被取代那條的開始點（遊戲端處理），所以留 -1
            if n["dist"] < 0 and when in WHEN_DIST:
                n["dist"] = WHEN_DIST[when]
            elif n["dist"] < 0 and not (n.get("replace", False) and n["kind"] == "corner"):
                n["dist"] = 0.0
        else:
            n["after_prev"] = True
            if n["dist"] < 0:
                n["dist"] = 0.0
    if not out:
        out.append({"type": "chat"})
    return out


def canon(actions):
    """比較用：去掉不影響行為的欄位差異。"""
    res = []
    for x in actions:
        if x["type"] == "note":
            n = x["note"]
            k = n["kind"]
            item = ("note", k, n["dir"] if k != "straight" else 0,
                    (n["angle"] if n["angle_given"] else None) if k == "corner" else None,
                    tuple(sorted(n["mods"])) if k == "corner" else (),
                    round(float(n["dist"]), 1), round(float(n["amount"]), 1) if k == "lane" else 0.0,
                    tuple(sorted(n["mods"])) if k == "lane" else (),
                    bool(n.get("temp", False)) if k == "lane" else False,
                    bool(n["after_prev"]), bool(n.get("replace", False)),
                    int(n.get("target", 1)) if n.get("replace", False) else 1)
        elif x["type"] == "cmd":
            item = ("cmd", x["cmd"])
        elif x["type"] == "fix":
            item = ("fix", x["fix"], int(x.get("target", 1)) if x["fix"] in TARGETED_FIX else 1)
        elif x["type"] == "ask":
            item = ("ask",)
        elif x["type"] == "answer":
            item = ("answer", x.get("dir"), round(float(x["dist"]), 1) if "dist" in x else None)
        else:
            item = ("chat",)
        res.append(item)
    return res
