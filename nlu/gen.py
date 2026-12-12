"""合成訓練資料：先決定指令（答案），再隨機寫成各種說法。答案由產生器決定，不靠任何解析器。

用法：python nlu/gen.py --n 12000 --seed 1 --out data/nlu/train.jsonl
      python nlu/gen.py --n 1000 --seed 2 --out data/nlu/dev.jsonl --utterances data/nlu/dev_utt.jsonl

每一句話：
  1. 隨機挑 1–3 個子句（轉彎、平移、超車、修正、閒聊…），每個子句記下它的答案（各題的選項、每個數字的角色）。
  2. 用連接詞串起來，加語助詞。
  3. 用 pre.split() 重新切開；切出來的子句和數字跟產生時一樣才收（不一樣的比例印出來，順便檢查切句規則）。
  4. 輸出 laya-train 讀的 JSONL：每個子句一列 {state, questions, expected}。
"""

import argparse
import json
import random
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import pre  # noqa: E402
import schema  # noqa: E402

R = random.Random()

DIGITS = "零一二三四五六七八九"


def cn(v: int) -> str:
    """數字的中文寫法（隨機選一種常見的）。"""
    if v < 10:
        return "兩" if v == 2 and R.random() < 0.5 else DIGITS[v]
    if v < 100:
        t, o = divmod(v, 10)
        head = "" if t == 1 and R.random() < 0.7 else DIGITS[t]
        return head + "十" + (DIGITS[o] if o else "")
    h, rest = divmod(v, 100)
    hs = ("兩" if h == 2 and R.random() < 0.6 else DIGITS[h]) + "百"
    if h == 1 and R.random() < 0.15:
        hs = "百"
    if rest == 0:
        return hs
    t, o = divmod(rest, 10)
    if t == 0:
        return hs + "零" + DIGITS[o]
    if o == 0:
        return hs + DIGITS[t] + ("" if R.random() < 0.5 else "十")
    return hs + DIGITS[t] + "十" + DIGITS[o]


def rally_digits(v: int) -> str:
    """拉力領航員的逐位念法：45 →「四五」、90 →「九零」。"""
    return "".join(DIGITS[int(c)] for c in str(v))


def num(v: int, role: str, slots: list, style=None) -> str:
    """寫出一個數字，並記下它的角色（依出現順序）。"""
    slots.append((v, role))
    style = style or R.choices(["ar", "cn", "rally"], [0.55, 0.4, 0.05])[0]
    if style == "rally" and 10 <= v < 1000 and not (v % 100 == 0):
        return rally_digits(v)
    if style == "cn":
        return cn(v)
    return str(v)


def pick(*opts):
    return R.choice(opts)


def wpick(pairs):
    opts, w = zip(*pairs)
    return R.choices(opts, w)[0]


SIDE = {"left": "左", "right": "右"}


def rand_dist():
    if R.random() < 0.7:
        return R.choice([20, 30, 40, 50, 60, 70, 80, 100, 100, 120, 150, 150, 200, 250, 300])
    return R.randrange(20, 400, 5)


def rand_angle():
    if R.random() < 0.8:
        return R.choice([30, 45, 45, 60, 90, 90, 90, 135, 180])
    return R.randrange(10, 175, 5)


def dist_text(slots, lab=None):
    d = rand_dist()
    n = num(d, "dist", slots)
    t = wpick([
        (f"{n}後", 5), (f"{n}公尺後", 2), (f"{n}米後", 1), (f"{n}m後", 0.5), (f"再{n}", 1.5),
        (f"{n}之後", 1), (f"過{n}", 0.5), (f"大概{n}後", 0.5), (f"{n} ", 1.5), (f"再{n}公尺", 0.7),
        (f"{n}以後", 0.5), (f"等一下{n}後", 0.3), (f"前面{n}", 0.4),
    ])
    if lab is not None:  # 有數字時數字優先，但詞還是照實標
        lab["when"] = "soon" if t.startswith("等一下") else ("ahead" if t.startswith("前面") else "none")
    return t


NOW_WORDS = ["現在", "馬上", "立刻", "直接", "這裡"]
AHEAD_WORDS = ["前面", "前方", "前頭", "前面要", "在前面", "前面那邊"]
SOON_WORDS = ["等一下", "待會", "等等", "待會兒", "再過去", "等下", "晚點"]
REPLACE_WORDS = ["改成", "換成", "改", "改為", "改成要", "那改成", "改一下", "換"]


def when_text(lab, first):
    """沒有數字的時機詞：現在／前面／等一下。回傳文字（可能空）。"""
    r = R.random()
    if r < 0.35 and first:
        lab["when"] = "now"
        return R.choice(NOW_WORDS)
    if r < 0.7:
        lab["when"] = "ahead"
        return R.choice(AHEAD_WORDS)
    lab["when"] = "soon"
    return R.choice(SOON_WORDS)


def maybe_replace(text, lab, first):
    if first and R.random() < 0.08:
        lab["edit"] = "replace"
        return R.choice(REPLACE_WORDS) + text
    return text


def blank():
    return {"kind": "chat", "dir": "none", "angle_word": "none", "lane_size": "normal",
            "mod": "none", "fix": "none", "fix_size": "normal", "when": "none", "edit": "new"}


# ---------------------------------------------------------------- 各種子句


def c_corner(first):
    lab = blank()
    lab["kind"] = "corner"
    side = R.choice(["left", "right"])
    lab["dir"] = side
    s = SIDE[side]
    slots = []
    if R.random() < 0.06:  # 沒講方向（車手會回問）
        lab["dir"] = "none"
        pre_txt = dist_text(slots, lab) if R.random() < 0.4 else ""
        return pre_txt + R.choice(["轉", "轉彎", "要轉了", "準備轉", "彎", "轉轉轉", "快轉", "該轉了"]), lab, slots
    pre_txt = ""
    r = R.random()
    if r < 0.5:
        pre_txt = dist_text(slots, lab)
    elif r < 0.8:
        pre_txt = when_text(lab, first)
    # 角度：數字、形容詞，或都沒有
    r = R.random()
    if r < 0.65:
        a = rand_angle()
        an = num(a, "angle", slots, "rally" if R.random() < 0.15 else None)
        turn = wpick([
            (f"{s}{an}", 5), (f"{s}轉{an}度", 2), (f"{s}轉{an}", 1.5), (f"{s}邊{an}度", 0.7),
            (f"往{s}轉{an}度", 0.7), (f"{s}{an}度", 1), (f"{s} {an}", 1), (f"{s}手{an}", 0.3),
            (f"{s}彎{an}", 0.5), (f"{s}轉個{an}度", 0.3),
        ])
    elif r < 0.9:
        a, words = R.choice([
            ("30", ["微彎", "小彎", "很緩"]), ("45", ["緩彎", "緩"]), ("60", ["中彎"]),
            ("90", ["直角", "急彎", "直角彎", "急"]), ("135", ["銳角", "很急", "超急", "非常急"]),
            ("180", ["髮夾彎", "髮夾", "迴轉", "U彎", "掉頭"]),
        ])
        lab["angle_word"] = a
        w = R.choice(words)
        turn = wpick([(f"{s}{w}", 3), (f"{s}邊{w}", 1), (f"{w}{s}轉", 1), (f"{s}轉{w}", 0.5)])
    else:
        turn = pick(f"{s}轉", f"{s}彎", f"往{s}轉", f"{s}邊轉", f"{s}")
    mod = ""
    if R.random() < 0.15:
        m, words = R.choice([("tightens", ["收緊", "會收緊", "越來越急", "會收"]),
                             ("opens", ["放寬", "會放寬", "越來越緩", "會打開"]),
                             ("dont_cut", ["別切", "不要切"]), ("caution", ["小心", "注意"])])
        lab["mod"] = m
        mod = R.choice(words)
    text = maybe_replace(pre_txt + turn + mod, lab, first)
    return text, lab, slots


def c_lane(first):
    lab = blank()
    lab["kind"] = "lane"
    side = R.choice(["left", "right"])
    lab["dir"] = side
    s = SIDE[side]
    slots = []
    if R.random() < 0.06:
        lab["dir"] = "none"
        lab["lane_size"] = R.choice(["normal", "small"])
        return R.choice(["靠邊", "往旁邊移", "躲一下", "讓一下", "偏一點", "靠過去"]), lab, slots
    if R.random() < 0.12:  # 其他平移動詞
        v = R.choice([f"躲到{s}邊", f"{s}邊讓開", f"擠到{s}邊", f"挪到{s}邊", f"{s}邊一點"])
        lab["lane_size"] = "small" if v.endswith("一點") else "normal"
        return v, lab, slots
    pre_txt = ""
    if R.random() < 0.35:
        pre_txt = dist_text(slots, lab)
    elif R.random() < 0.15 and first:
        pre_txt = R.choice(NOW_WORDS)
        lab["when"] = "now"
    verb = wpick([(f"靠{s}", 5), (f"往{s}移", 1.5), (f"偏{s}", 1.5), (f"往{s}", 1), (f"{s}移", 1),
                  (f"換到{s}邊", 0.7), (f"切到{s}邊", 0.5), (f"{s}邊靠", 1), (f"靠{s}邊", 1.5), (f"往{s}邊靠", 0.7)])
    r = R.random()
    if r < 0.4:
        lab["lane_size"] = "normal"
        tail = ""
    elif r < 0.65:
        lab["lane_size"] = "small"
        tail = R.choice(["一點", "一下", "一些", "一點點"])
    elif r < 0.8:
        lab["lane_size"] = "big"
        tail = R.choice(["多一點", "很多", "大一點", "多一些"])
    else:
        lab["lane_size"] = "number"
        m = R.choice([1, 2, 2, 3, 3, 4, 5, 6])
        n = num(m, "meters", slots, "cn" if R.random() < 0.4 else "ar")
        tail = R.choice([f"{n}公尺", f"{n}米", f"{n}m", f" {n}公尺", f"{n}格"])
    text = pre_txt + verb + tail
    # 「左左左」「右！」
    if not slots and R.random() < 0.12:
        text = s * R.choice([1, 2, 3]) + R.choice(["", "邊", ""])
        lab["lane_size"] = "small"
        return text, lab, slots
    return maybe_replace(text, lab, first), lab, slots


def c_pass(first):
    lab = blank()
    lab["kind"] = "pass"
    slots = []
    pre_txt = dist_text(slots, lab) if R.random() < 0.2 else ""
    if R.random() < 0.85:
        side = R.choice(["left", "right"])
        lab["dir"] = side
        s = SIDE[side]
        v = wpick([(f"從{s}超車", 4), (f"{s}邊超過去", 2), (f"從{s}邊超他", 1.5), (f"從{s}邊超", 1.5),
                   (f"{s}邊超車", 2), (f"走{s}邊超過他", 1), (f"從{s}超越", 0.7), (f"{s}側超前", 0.5)])
    else:
        v = pick("超車", "超過去", "超他", "超過前面那台", "超前")
    return maybe_replace(pre_txt + v, lab, first), lab, slots


def c_simple(kind, words):
    lab = blank()
    lab["kind"] = kind
    return R.choice(words), lab, []


def c_fix(first):
    lab = blank()
    lab["kind"] = "fix"
    side = R.choice(["left", "right"])
    sd = SIDE[side]
    f, words, big = R.choice([
        ("cancel", ["不是", "不是啦", "錯了", "取消", "算了", "講錯了", "說錯", "剛剛那個不算", "不對不對",
                    "那句不算", "剛才的作廢", "收回", "剛剛的不要", "不對"], []),
        ("flip", ["反了", "相反", "另一邊啦", "反過來", "方向反了", "反了反了", "是另一邊", "錯邊了", "邊反了",
                  "不對是另一側", "左右弄反了"], []),
        ("tighter", ["更急", "再急一點", "轉多一點", "多轉一點", "角度大一點", "比較急", "再多轉",
                     "轉不夠", "轉太小", "還不夠轉", "少轉了", "不夠急", "多一點", "再多一點", "多一些", "多點",
                     "不夠", "還不夠", f"{sd}轉多一點", "再多一點點", "多一點點"],
         ["多很多", "多轉很多", "再多很多", "多轉超多", "差很多再多轉"]),
        ("looser", ["沒那麼急", "緩一點", "轉少一點", "少轉一點", "角度小一點", "比較緩", "沒那麼多",
                    "轉超過了", "轉過頭了", "轉太大", "多轉了", "太急了", "少一點", "少一些", "少點", "太多了",
                    "轉太多", "再少一點", f"{sd}轉少一點", "少一點點"],
         ["少很多", "少轉很多", "轉太多了少很多", "少超多"]),
        ("earlier", ["早一點", "提早", "早點", "再早一點", "要早點轉", "提早一點", "轉得太晚", "晚了",
                     "太慢轉了", "轉太晚了", "近一點", "再近一點", "近一點就轉", f"近一點就{sd}轉", "近一些",
                     "近點", f"早一點{sd}轉"],
         ["近很多", "早很多", "近超多"]),
        ("later", ["晚一點", "晚點", "延後", "再晚一點", "晚點轉", "等一下再轉", "轉得太早", "早了", "太早了",
                   "轉太早了", "遠一點", "再遠一點", "遠一點再轉", f"遠一點後才{sd}轉", "遠一些", "遠點",
                   "過去一點再轉", f"晚一點才{sd}轉"],
         ["遠很多", "晚很多", "遠超多", "再遠很多"]),
        ("straighten", ["打直", "回正", "拉直", "擺正", "方向盤打直", "別再轉了", "不要再轉", "停止轉彎", "轉正",
                        "打直打直", "回正回正", "先打直", "車頭擺正", "別轉了打直"], []),
        ("clear", ["不要轉了", "改直走", "全部取消", "都取消", "通通不要", "全部不要了", "剛剛的全部取消",
                   "直走就好", "全部作廢", "剛剛說的都不算", "都不要轉"], []),
    ])
    lab["fix"] = f
    if big and R.random() < 0.3:
        lab["fix_size"] = "big"
        t = R.choice(big)
    else:
        t = R.choice(words)
    if sd in t:
        lab["dir"] = side
    return t, lab, []


def c_answer(asked):
    """回答車手剛問的：asked = "dir"（左還是右？）或 "dist"（什麼時候轉？）。"""
    lab = blank()
    lab["kind"] = "answer"
    slots = []
    if asked == "dir":
        side = R.choice(["left", "right"])
        lab["dir"] = side
        sd = SIDE[side]
        t = R.choice([sd, f"{sd}邊", f"往{sd}", f"{sd}啦", f"{sd}邊啦", f"{sd}轉", f"往{sd}邊", f"是{sd}",
                      f"{sd}{sd}", f"{sd}邊喔"])
        parts = [(t, lab, slots)]
        if R.random() < 0.25:  # 順便講什麼時候（切開後是第二段回答）
            lab2, slots2 = dict(blank(), kind="answer"), []
            if R.random() < 0.5:
                t2 = when_text(lab2, True)
            else:
                n = num(rand_dist(), "dist", slots2)
                t2 = R.choice([f"{n}後", f"再{n}", f"{n}公尺後"])
            parts.append((t2, lab2, slots2))
        return parts
    if R.random() < 0.55:
        w = when_text(lab, True)
        t = w + R.choice(["", "", "啦", "喔", "就好", "吧"]) if R.random() < 0.8 else R.choice(["就", "就是"]) + w
        return [(t, lab, slots)]
    if R.random() < 0.12:
        slots.append((0, "dist"))
        return [("0", lab, slots)]
    n = num(rand_dist(), "dist", slots)
    return [(R.choice([n, f"{n}後", f"大概{n}", f"{n}公尺", f"再{n}", f"{n}米後", f"{n}左右"]), lab, slots)]


def c_mod(first):
    lab = blank()
    lab["kind"] = "mod"
    m, words = R.choice([("tightens", ["會收緊", "收緊", "越來越急", "後面會變急"]),
                         ("opens", ["會放寬", "放寬", "越來越緩", "會打開"]),
                         ("dont_cut", ["別切", "不要切", "不能切"]),
                         ("caution", ["小心", "注意", "危險", "小心喔", "注意一下"])])
    lab["mod"] = m
    return R.choice(words), lab, []


def c_dist(first):
    lab = blank()
    lab["kind"] = "dist"
    slots = []
    d = rand_dist()
    n = num(d, "dist", slots)
    return pick(f"{n}後", f"再{n}", f"{n}公尺後", f"大概{n}後", f"{n}米之後", f"{n}公尺", f"{n}米",
                f"在{n}公尺後", f"{n}", f"距離{n}"), lab, slots


KINDS = [
    (c_corner, 30), (c_lane, 14), (c_pass, 6), (c_fix, 9), (c_mod, 3),
    (lambda f: c_simple("straight", ["直線", "直的", "全油", "踩到底", "直線全速", "直路", "全速"]), 3),
    (lambda f: c_simple("brake", ["煞車", "煞", "急煞", "煞煞煞", "踩煞車", "快煞車", "剎"]), 4),
    (lambda f: c_simple("slow", ["慢一點", "減速", "收油", "慢點", "放慢", "開慢一點", "太快了", "鬆油門", "放油", "油收一點"]), 4),
    (lambda f: c_simple("stop", ["停車", "停下來", "停", "停下", "先停"]), 2),
    (lambda f: c_simple("go", ["出發", "衝", "加速", "快一點", "走吧", "開車", "繼續", "快點", "催下去", "快", "油門踩下去", "全力加速", "GO"]), 4),
    (lambda f: c_simple("chat", ["讚", "好險", "你很爛欸", "哈哈", "加油", "不錯喔", "嗯", "好", "那個", "怎麼辦",
                                 "我看不到", "這什麼路", "太神啦", "OK", "好喔", "厲害", "蛤", "等等我想一下",
                                 "這台車好難開", "幹", "好像不太對", "你在幹嘛",
                                 "靠北", "靠夭", "你在搞什麼", "完了啦", "哇", "天啊", "還行", "好恐怖"]), 6),
]
FILL_END = ["", "", "", "喔", "啦", "！", "欸", "吧"]


def utterance(asked=None):
    if asked and R.random() < 0.6:
        parts = c_answer(asked)
        text = R.choice([" ", "，"]).join(t for t, _, _ in parts) + R.choice(FILL_END)
        return text, parts
    n = R.choices([1, 2, 3], [0.6, 0.3, 0.1])[0]
    parts = []
    for i in range(n):
        fn = R.choices([k for k, _ in KINDS], [w for _, w in KINDS])[0]
        if i == 0 and fn is c_dist:
            continue
        parts.append(fn(i == 0))
    # 只有距離的子句放在轉彎前面或後面（「一百後，左90」「左45，一百後」「右90 100」）
    last = parts[-1] if parts else None
    if last and last[1]["kind"] == "corner" and last[1]["dir"] != "none" and not any(r == "dist" for _, r in last[2]):
        if R.random() < 0.15:
            parts.append(c_dist(False))
    if parts and parts[0][1]["edit"] == "replace" and R.random() < 0.3:
        parts.insert(0, (R.choice(["不是", "不對", "錯了", "不是啦"]), dict(blank(), kind="fix", fix="cancel"), []))
    text = ""
    for i, (t, lab, slots) in enumerate(parts):
        if i > 0:
            prev_kind = parts[i - 1][1]["kind"]
            j = wpick([("，", 5), (" ", 2), ("然後", 2), ("再來", 0.5), ("接著", 0.5), ("、", 0.5)])
            if lab["kind"] == "corner" and prev_kind == "corner":
                j = wpick([("，", 3), ("接", 3), ("然後", 1), ("", 1.5 if t[0] in "左右" else 0), (" ", 1)])
            text += j
        text += t + R.choice(FILL_END)
    return text, parts


def to_rows(text, parts, asked=None):
    """切開後對得上才回傳 rows；對不上回傳 None。"""
    clauses = pre.split(text)
    if len(clauses) != len(parts):
        return None
    rows = []
    utt = pre.normalize(text)
    for c, (_, lab, slots) in zip(clauses, parts):
        if [n.value for n in c.numbers] != [v for v, _ in slots]:
            return None
        if len(slots) > schema.MAX_NUMBERS:
            return None
        exp = dict(lab)
        for i, (_, role) in enumerate(slots):
            exp[f"n{i}"] = role
        rows.append({"state": schema.state(c, utt, asked), "questions": schema.questions(c), "expected": exp})
    return rows


def gold_actions(text, parts):
    clauses = pre.split(text)
    answers = []
    for c, (_, lab, slots) in zip(clauses, parts):
        a = {k: (v, 1.0) for k, v in lab.items()}
        for i, (_, role) in enumerate(slots):
            a[f"n{i}"] = (role, 1.0)
        answers.append(a)
    return schema.assemble(clauses, answers)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--n", type=int, default=12000, help="幾句話")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--out", required=True)
    ap.add_argument("--utterances", help="另外存整句和標準答案（評測用）")
    ap.add_argument("--asked", type=float, default=0.25, help="多少比例的句子是在車手問了問題之後說的")
    args = ap.parse_args()
    R.seed(args.seed)
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    ok = bad = 0
    bad_examples = []
    utt_f = open(args.utterances, "w") if args.utterances else None
    with out.open("w") as f:
        while ok < args.n:
            asked = R.choice(["dir", "dist"]) if R.random() < args.asked else None
            text, parts = utterance(asked)
            if not parts:
                continue
            rows = to_rows(text, parts, asked)
            if rows is None:
                bad += 1
                if len(bad_examples) < 15:
                    bad_examples.append(text)
                continue
            ok += 1
            for r in rows:
                f.write(json.dumps(r, ensure_ascii=False) + "\n")
            if utt_f:
                utt_f.write(json.dumps({"text": text, "asked": asked, "gold": gold_actions(text, parts)}, ensure_ascii=False) + "\n")
    print(f"{ok} 句收下，{bad} 句切不對（{bad / (ok + bad):.1%}）")
    for t in bad_examples:
        print("  切不對：", t, "→", [c.text for c in pre.split(t)])


if __name__ == "__main__":
    main()
