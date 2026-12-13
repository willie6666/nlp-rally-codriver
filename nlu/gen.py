"""合成訓練資料：先決定指令（答案），再隨機寫成各種說法。答案由產生器決定，不靠任何解析器。

用法：python nlu/gen.py --n 12000 --seed 1 --out data/nlu/train.jsonl
      python nlu/gen.py --n 1000 --seed 2 --out data/nlu/dev.jsonl --utterances data/nlu/dev_utt.jsonl

每一句話：
  1. 隨機挑 1–3 個子句（轉彎、平移、超車、修正、閒聊…），每個子句記下它的答案（各題的選項、每個數字的角色）。
  2. 用連接詞串起來，加語助詞；記下子句的分界（切點），連接詞（然後、接、，）算下一段的開頭。
  3. pre.read() 讀數字後照切點切開；數字對得上才收。
  4. 輸出 laya-train 讀的 JSONL：
     - 一列「切句」{整句 → 每個候選切點要不要切}（切點全部＋隨機幾個不切的＋標點旁邊的）
     - 每個子句一列 {state, questions, expected}。
"""

import argparse
from collections import Counter
import json
import random
import re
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
    return {"kind": "chat", "dir": "none", "angle_word": "none", "lane_size": "normal", "lane_hold": "stay",
            "mod": "none", "fix": "none", "fix_size": "normal", "when": "none", "edit": "new", "target": "1",
            "manner": "none"}


# 怎麼轉：慢慢／輕輕 = gentle（弧線放大）、快速／用力／重 = sharp（弧線縮小）
MANNER_WORDS = {
    "gentle": ["慢慢", "慢慢地", "輕輕", "輕輕地", "緩緩地", "溫和地", "柔柔地", "順順地", "平順地", "輕柔地", "慢慢的",
               "輕輕的", "緩慢地", "小力", "輕一點"],
    "sharp": ["快速", "快速地", "用力", "大力", "重", "重重地", "猛", "猛力", "迅速", "急速", "狠狠地", "用力地", "大力地",
              "快快", "一口氣"],
}
MANNER_TAIL = {
    "gentle": ["慢慢的", "輕一點", "慢慢轉", "輕輕轉", "柔一點", "慢慢打", "輕輕的", "不要太猛", "溫和一點", "順順的"],
    "sharp": ["用力一點", "用力轉", "大力一點", "快速轉", "猛一點", "狠一點", "一口氣轉過去", "重一點", "快快轉"],
}


def manner_text(lab, p=0.2):
    if R.random() >= p:
        return ""
    m = R.choice(["gentle", "sharp"])
    lab["manner"] = m
    return R.choice(MANNER_WORDS[m])


# ---------------------------------------------------------------- 之前的指令（state 裡的清單）

HIST = []  # 這句話說出口時，之前還沒做完的指令（舊 → 新），utterance() 每句重抽
WORD_ANGLES = {30: ["微彎", "小彎"], 45: ["緩彎", "緩轉"], 60: ["中彎"], 90: ["急彎", "急轉", "直角", "直角彎"],
               135: ["銳角", "很急的彎", "超急的"], 180: ["髮夾彎", "迴轉", "U彎"]}


def rand_hist():
    if R.random() < 0.3:
        return []
    hist = []
    for _ in range(R.choices([1, 2, 3], [0.3, 0.4, 0.3])[0]):
        k = R.choices(["corner", "lane", "pass"], [0.65, 0.25, 0.1])[0]
        n = {"kind": k, "dir": R.choice([1, -1]), "angle": 90, "angle_given": True, "amount": 0.0,
             "in": 0 if R.random() < 0.15 else rand_dist()}
        if k == "corner":
            n["angle"] = R.choice(list(WORD_ANGLES)) if R.random() < 0.7 else rand_angle()
            n["angle_given"] = R.random() < 0.9
        elif k == "lane":
            n["amount"] = R.choice([1.5, 3.0, 3.0, 5.0, 2.0])
            n["temp"] = R.random() < 0.25
        hist.append(n)
    # 最近的在後面；離車子越近的通常越早講，大致照距離排（不強求）
    return hist


def _matches(n, key):
    return all(n.get(k) == v for k, v in key.items())


def ref_desc(t_idx, slots):
    """描述清單裡第 t_idx 條（0 = 最舊），只用在清單裡唯一對得上的說法。回傳文字或 None。"""
    n = HIST[t_idx]
    s = "左" if n["dir"] > 0 else "右"
    cands = []  # (說法, 對照的屬性, 權重, 數字)
    if n["kind"] == "corner":
        k = {"kind": "corner", "dir": n["dir"]}
        cands += [(t, k, 1, None) for t in [f"{s}轉", f"{s}轉那個", f"{s}彎", f"往{s}轉", f"向{s}轉", f"{s}邊那個彎",
                                            f"{s}邊的彎", f"轉{s}", f"{s}轉的"]]
        if n["angle_given"]:
            ka = dict(k, angle=n["angle"], angle_given=True)
            for w in WORD_ANGLES.get(n["angle"], []):
                cands += [(t, ka, 1.5, None) for t in [f"{s}{w}", f"向{s}{w}", f"往{s}{w}", f"{s}邊{w}", f"{s}邊那個{w}"]]
                cands.append((w, {"kind": "corner", "angle": n["angle"], "angle_given": True}, 1, None))
            cands += [(t, ka, 1.5, n["angle"]) for t in ["{s}{a}", "{s}轉{a}", "{s}轉{a}度", "往{s}{a}度"]]
        cands += [(t, {"kind": "corner"}, 0.7, None) for t in ["那個彎", "轉彎那個", "轉彎的"]]
        if n["in"] <= 0:
            cands += [(t, {"in": 0}, 0.7, None) for t in ["正在轉的", "現在在轉的", "正在轉的那個彎"]]
    elif n["kind"] == "lane":
        k = {"kind": "lane", "dir": n["dir"]}
        cands += [(t, k, 1, None) for t in [f"靠{s}", f"往{s}移", f"靠{s}邊", f"{s}移", f"靠{s}的", f"往{s}靠"]]
        cands += [(t, {"kind": "lane"}, 0.7, None) for t in ["靠邊", "平移", "換車道"]]
    else:
        k = {"kind": "pass", "dir": n["dir"]}
        cands += [(t, k, 1, None) for t in [f"從{s}超", f"從{s}超車", f"{s}邊超車", f"從{s}邊超"]]
        cands += [(t, {"kind": "pass"}, 1, None) for t in ["超車", "超他", "超過去"]]
    t_pos = len(HIST) - t_idx  # 清單編號，1 = 最近
    if t_pos == 1:
        cands += [(t, None, 0.5, None) for t in ["剛剛那個", "最後那個", "剛才那條", "最新那個", "剛講的"]]
    elif t_pos == 2:
        cands += [(t, None, 0.4, None) for t in ["上上個", "上上條", "再前面那個"]]
    ok = [c for c in cands if c[1] is None or [i for i, h in enumerate(HIST) if _matches(h, c[1])] == [t_idx]]
    if not ok:
        return None
    t, _, _, a = R.choices(ok, [c[2] for c in ok])[0]
    if a is not None:
        t = t.format(s=s, a=num(a, "other", slots))
    tail = R.choice(["", "", "", "那個", "那條", "的"]) if not t.endswith(("那個", "的", "那條")) else ""
    return t + tail


def pick_target(kinds):
    """挑清單裡要改的那條（種類要在 kinds 裡）。回傳 (0 起算的索引, 清單編號) 或 None。"""
    idx = [i for i, h in enumerate(HIST) if h["kind"] in kinds]
    if not idx:
        return None
    i = R.choice(idx)
    return i, str(len(HIST) - i)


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
        if R.random() < 0.3:  # 有角度沒方向：「轉九十」
            an = num(rand_angle(), "angle", slots)
            return pre_txt + R.choice([f"轉{an}", f"轉{an}度", f"轉個{an}", f"要轉{an}度", f"彎{an}"]), lab, slots
        return pre_txt + R.choice(["轉", "轉彎", "要轉了", "準備轉", "彎", "轉轉轉", "快轉", "該轉了",
                                   "要轉彎了", "準備要轉", "快要轉了", "有彎", "要彎了", "等下要轉"]), lab, slots
    pre_txt = ""
    r = R.random()
    if r < 0.5:
        pre_txt = dist_text(slots, lab)
    elif r < 0.8:
        pre_txt = when_text(lab, first)
    # 「向左一點點」= 方向盤往左一點（小角度）；靠／移／閃 才是平移車線。
    # 時機照實標（沒講 = none）：「沒講時機就是現在」是 schema.assemble 的意思規則，不要塞進「什麼時候做？」的答案
    if R.random() < 0.1:
        lab["angle_word"] = "10"
        tail = R.choice(["一點", "一點點", "一下", "一些", "一點就好", "一點點就好"])
        v = wpick([(f"向{s}", 3), (f"往{s}", 3), (f"朝{s}", 1), (f"向{s}轉", 1), (f"往{s}轉", 1), (f"{s}轉", 1.5),
                   (f"方向盤往{s}", 1), (f"方向盤向{s}", 0.5), (f"往{s}打", 1), (f"{s}打", 0.5), (f"頭往{s}", 0.7),
                   (f"車頭往{s}", 0.7), (f"車頭向{s}", 0.5), (f"往{s}拐", 0.3)])
        text = maybe_replace(pre_txt + manner_text(lab, 0.15) + v + tail, lab, first)
        return text, lab, slots
    # 角度：數字、形容詞，或都沒有
    r = R.random()
    if r < 0.08:  # 角度放前面：「五十度向左」「一百後四十五度往右」
        an = num(rand_angle(), "angle", slots)
        turn = wpick([(f"{an}度向{s}", 2), (f"{an}度往{s}", 2), (f"{an}度{s}轉", 1.5), (f"{an}度{s}", 1),
                      (f"{an}度的{s}彎", 0.5), (f"轉{an}度往{s}", 0.5), (f"{an}度朝{s}", 0.5)])
    elif r < 0.65:
        a = rand_angle()
        an = num(a, "angle", slots, "rally" if R.random() < 0.15 else None)
        turn = wpick([
            (f"{s}{an}", 5), (f"{s}轉{an}度", 2), (f"{s}轉{an}", 1.5), (f"{s}邊{an}度", 0.7),
            (f"往{s}轉{an}度", 0.7), (f"{s}{an}度", 1), (f"{s} {an}", 1), (f"{s}手{an}", 0.3),
            (f"{s}彎{an}", 0.5), (f"{s}轉個{an}度", 0.3), (f"往{s}打{an}", 0.4), (f"向{s}甩{an}", 0.3),
            (f"朝{s}轉{an}度", 0.3), (f"往{s}拐{an}", 0.3), (f"向{s}{an}度", 0.3),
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
    elif R.random() < 0.25:  # 「稍微右轉」= 小角度
        lab["angle_word"] = "30"
        turn = R.choice(["稍微", "稍稍", "微微", "稍微往", "稍微向", "輕微"]) + pick(f"{s}轉", f"{s}", f"{s}彎", f"{s}邊轉", f"{s}打")
        turn = turn.replace("往往", "往").replace("向向", "向")
    else:
        turn = pick(f"{s}轉", f"{s}彎", f"往{s}轉", f"{s}邊轉", f"{s}",
                    f"往{s}", f"向{s}", f"朝{s}", f"向{s}轉", f"朝{s}轉", f"往{s}拐", f"{s}拐", f"向{s}拐",
                    f"往{s}甩", f"向{s}甩", f"{s}甩", f"往{s}打", f"{s}打", f"方向盤往{s}", f"往{s}邊轉過去")
    mod = ""
    if R.random() < 0.15:
        m, words = R.choice([("tightens", ["收緊", "會收緊", "越來越急", "會收"]),
                             ("opens", ["放寬", "會放寬", "越來越緩", "會打開"]),
                             ("dont_cut", ["別切", "不要切"]), ("caution", ["小心", "注意"])])
        lab["mod"] = m
        mod = R.choice(words)
    man = manner_text(lab, 0.22)
    if man and R.random() < 0.15 and not mod:  # 放在後面：「右90 慢慢的」（同一段，不切開）
        text = maybe_replace(pre_txt + turn + R.choice(MANNER_TAIL[lab["manner"]]), lab, first)
    else:
        text = maybe_replace(pre_txt + man + turn + mod, lab, first)
    return text, lab, slots


TEMP_BACK = ["再回來", "就回來", "再回原車道", "再回去", "等等再回來", "過了再回來", "等一下就回來",
             "一會兒再回來", "一陣子就回來", "一段就回來", "等等回原位", "再回中間", "待會回來", "一下子就回來"]
STAY_WORDS = [("一直", ""), ("", "就好"), ("", "不用回來"), ("", "不要回來"), ("", "就待著"), ("一直", "不要回來"),
              ("", "就一直靠著")]


def temp_lane(text, lab, slots):
    """「暫時靠左」「先靠右再回來」：平移過去、開一段自己回來（lane_hold = temp）。"""
    lab["lane_hold"] = "temp"
    r = R.random()
    if r < 0.45:
        return R.choice(["暫時", "暫時", "短暫", "暫時先", "先暫時", "臨時"]) + text
    back = R.choice(TEMP_BACK)
    if back.startswith("一陣子") or back.startswith("一段"):
        slots.append((1, "other"))  # pre.py 會把「一陣子」的「一」讀成數字
    return (R.choice(["先", "先", ""]) + text + back) if r < 0.9 else ("暫時" + text + back)


def c_lane(first):
    lab = blank()
    lab["kind"] = "lane"
    side = R.choice(["left", "right"])
    lab["dir"] = side
    s = SIDE[side]
    slots = []
    if R.random() < 0.06:
        lab["dir"] = "none"
        t, lab["lane_size"] = R.choice([("靠邊", "normal"), ("往旁邊移", "normal"), ("靠過去", "normal"),
                                        ("躲一下", "small"), ("讓一下", "small"), ("偏一點", "small")])
        return t, lab, slots
    if R.random() < 0.3:  # 其他平移動詞（閃／貼／擠／躲 = 平移，不是轉彎）
        v = R.choice([f"躲到{s}邊", f"{s}邊讓開", f"擠到{s}邊", f"挪到{s}邊", f"{s}邊一點",
                      f"往{s}閃", f"閃{s}邊", f"{s}邊閃", f"閃到{s}邊", f"閃{s}", f"往{s}邊閃一下",
                      f"貼{s}", f"貼著{s}邊", f"貼{s}邊走", f"貼到{s}邊", f"擠{s}邊", f"往{s}擠",
                      f"躲{s}邊", f"{s}邊走", f"走{s}邊", f"靠{s}邊開", f"偏{s}邊開", f"往{s}邊挪",
                      f"挪{s}邊一點", f"閃{s}邊一點"])
        lab["lane_size"] = "small" if v.endswith("一點") else "normal"
        if R.random() < 0.12:
            v = temp_lane(v, lab, slots)
        return v, lab, slots
    pre_txt = ""
    if R.random() < 0.35:
        pre_txt = dist_text(slots, lab)
    elif R.random() < 0.15 and first:
        pre_txt = R.choice(NOW_WORDS)
        lab["when"] = "now"
    verb = wpick([(f"靠{s}", 5), (f"往{s}移", 1.5), (f"偏{s}", 1.5), (f"{s}移", 1),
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
    if tail == "" and R.random() < 0.15:  # 「稍微靠右」
        lab["lane_size"] = "small"
        verb = R.choice(["稍微", "稍稍", "微微"]) + verb
    core = manner_text(lab, 0.15) + verb + tail
    r = R.random()
    if r < 0.16:
        core = temp_lane(core, lab, slots)
    elif r < 0.21:  # 「一直靠右」「靠左就好」「靠右不用回來」：待在那邊
        a, b = R.choice(STAY_WORDS)
        core = a + core + b
    text = pre_txt + core
    # 「左左左」「右！」
    if not slots and R.random() < 0.12:
        text = R.choice([s * 2, s * 3, s + "邊", s * 2 + "邊"])  # 單一個「右」是轉彎
        lab["lane_size"] = "small"
        lab["lane_hold"] = "stay"
        lab["manner"] = "none"
        lab["when"] = "none"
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


# 抱怨式修正：說「剛剛哪裡錯」，要的修正是反方向（轉太少 → 多轉、太早轉 → 晚一點）
COMPLAINT = {
    "tighter": ["轉太少", "轉得太少", "轉不足", "打不夠", "打太少", "角度不足", "角度太小", "轉得不夠", "轉少了",
                "轉得太小", "還差一點角度", "打得不夠"],
    "looser": ["轉太兇", "轉太猛", "打太多", "打過頭", "轉得太多", "角度太大", "轉太多了", "打太大", "轉得太急",
               "轉太凶", "打得太多"],
    "later": ["太早轉", "轉早了", "太早轉彎", "轉得太早了", "提早轉了", "太早彎", "早轉了", "太早打", "彎太早"],
    "earlier": ["太晚轉", "轉晚了", "太晚轉彎", "轉得太慢", "太慢轉", "晚轉了", "太晚打", "彎太晚", "轉慢了"],
}


def complaint(f):
    core = R.choice(COMPLAINT[f])
    pre = R.choice(["", "", "", "你", "剛剛", "又", "你又", "你剛剛", "剛才"])
    post = R.choice(["", "", "了", "啦", "了啦", "了喔", "欸", "了吧"])
    if core.endswith("了") and post.startswith("了"):
        post = post[1:]
    return pre + core + post


REF_FIX = {
    "cancel": (("corner", "lane", "pass"), ["不要{d}了", "不要{d}好了", "{d}不要了", "{d}取消", "取消{d}", "{d}不算",
                                           "{d}取消掉", "剛剛的{d}不要了", "{d}算了", "{d}不用了", "不用{d}了",
                                           "{d}不要", "{d}先不要", "{d}當我沒說", "{d}作廢"]),
    "flip": (("corner", "lane", "pass"), ["{d}反了", "{d}是另一邊", "{d}方向反了", "{d}弄反了", "{d}左右相反"]),
    "tighter": (("corner", "lane"), None), "looser": (("corner", "lane"), None),
    "earlier": (("corner", "lane", "pass"), None), "later": (("corner", "lane", "pass"), None),
}
REF_FIX_WORDS = {
    "tighter": ["多一點", "多轉一點", "再多一點", "急一點", "多一些", "不夠"],
    "looser": ["少一點", "少轉一點", "緩一點", "少一些", "太多了", "沒那麼多"],
    "earlier": ["早一點", "近一點", "提早", "早點", "近一點再轉", "提早一點"],
    "later": ["晚一點", "遠一點", "延後", "晚點", "遠一點再轉", "再遠一點"],
}


def ref_fix(f, lab):
    """「不要向右急轉好了」「右90那個晚一點」：修正清單裡指定的那條。"""
    kinds, temps = REF_FIX[f]
    pt = pick_target(kinds)
    if not pt:
        return None
    slots = []
    d = ref_desc(pt[0], slots)
    if not d:
        return None
    if temps:
        t = R.choice(temps).format(d=d)
    else:
        w = complaint(f) if f in COMPLAINT and R.random() < 0.25 else R.choice(REF_FIX_WORDS[f])
        t = R.choice(["{d}{w}", "{d}{w}", "{d}的話{w}", "{d}那邊{w}", "把{d}{w}"]).format(d=d, w=w).replace("的的", "的")
    lab["target"] = pt[1]
    n = HIST[pt[0]]
    if ("左" in d or "右" in d) and n["kind"] != "none":
        lab["dir"] = "left" if n["dir"] > 0 else "right"
    return t, lab, slots


# 「多／少」用組合產生：修飾（再、還要、更、稍微…）、動詞（轉、打、往左…）、結尾（一點、一些…）兩邊用同一組，
# 只有「多／大／急」和「少／小／緩」不同 → 模型只能靠意思分辨，不能靠「再」這種字（v8 學成「再 = 多」：
# 資料裡「再…多」16 句、「再…少」2 句；「更多／更少」0 句）。
AMOUNT = {"tighter": ["多", "大", "急", "多", "大", "多"], "looser": ["少", "小", "緩", "少", "小", "少"]}
AMOUNT_CMP = {"tighter": ["更多", "更大", "更急", "多更多"], "looser": ["更少", "更小", "更緩", "少更多"]}
# 抱怨：說「太 X」要的是相反（「轉太少」= 多一點）
TOO = {"tighter": ["少", "小", "不夠", "淺"], "looser": ["多", "大", "急", "過頭", "猛"]}
AMT_PRE = ["", "", "", "再", "再", "還要", "還", "要", "稍微", "再稍微", "可以", "麻煩", "然後", "那就", "那", "再來",
           "幫我", "再給我"]
AMT_TAIL = ["一點", "一點", "一點點", "一些", "點", "些", "", "一點啦", "一點喔", "一下", "一些些"]


# 「彎加大」「角度減少」：講彎／角度變大變小（兩邊同一組名詞、修飾，只有 大 vs 小 不同）
CHANGE = {"tighter": ["加大", "變大", "大一點", "大", "放大", "大一些", "再大"],
          "looser": ["縮小", "變小", "小一點", "小", "減少", "小一些", "再小"]}
CHANGE_NOUN = ["彎", "彎", "角度", "彎度", "轉彎", "轉的角度", "這個彎", "彎道", "轉幅"]
# 「更早入彎」「入彎晚一點」「提早轉」：早 vs 晚（兩邊同一組修飾、動詞）
TIMING = {"earlier": ["早", "早", "提早", "提前", "早一點", "早點"], "later": ["晚", "晚", "延後", "延遲", "晚一點", "晚點"]}
TIMING_VERB = ["入彎", "入彎", "轉", "轉", "進彎", "打", "轉彎", "開始轉", "切進去", "打方向盤", "彎"]
TIMING_PRE = ["", "", "", "更", "再", "要", "要更", "稍微", "可以", "再更", "還要", "那就"]
TIMING_TOO = {"earlier": "晚", "later": "早"}  # 抱怨：「入彎太晚了」= 要早一點


def change_fix(f):
    noun = R.choice(CHANGE_NOUN)
    r = R.random()
    if r < 0.7:
        t = R.choice(["", "", "", "再", "要", "可以", "把"]) + noun + R.choice(["", "", "要", "再", "可以"]) + R.choice(CHANGE[f]) \
            + R.choice(["", "", "一點", "些", "喔", "啦"])
    else:  # 抱怨：「彎太小了」= 加大
        t = noun + R.choice(["太", "有點太", "還是太", "好像太"]) + ("小" if f == "tighter" else "大") + R.choice(["", "了", "了啦", "喔"])
    return t.replace("大一點一點", "大一點").replace("小一點一點", "小一點")


def timing_fix(f, sd):
    verb = R.choice(TIMING_VERB)
    if R.random() < 0.25:
        verb = R.choice([f"往{sd}", f"{sd}", f"向{sd}"]) + R.choice(["轉", "轉", "彎", "打"])
    w = R.choice(TIMING[f])
    r = R.random()
    if r < 0.45:  # 「更早入彎」「再晚一點轉」
        pre = R.choice(TIMING_PRE)
        if w.startswith(("提", "延")) and pre in ("更", "再更", "要更"):
            pre = R.choice(["", "要", "可以"])
        t = pre + w + R.choice(["", "", "一點", "些"] if len(w) == 1 else [""]) + verb
    elif r < 0.8:  # 「入彎早一點」「轉晚點」
        t = R.choice(["", "", "", "要", "可以"]) + verb + R.choice(["", "再", "要", "更"]) + w \
            + (R.choice(["一點", "一點", "點", "些"]) if len(w) == 1 else "")
    else:  # 抱怨：「入彎太晚了」
        t = R.choice(["", "", "你", "剛剛", "這樣"]) + verb + R.choice(["太", "有點太", "好像太", "還是太"]) + TIMING_TOO[f] \
            + R.choice(["", "了", "了啦", "喔"])
    return t.replace("一點一點", "一點")


def amount_fix(f, sd):
    """回傳 (文字, 有沒有講方向, 是不是「很多」)。"""
    verb = R.choice(["", "", "轉", "轉", "打", "轉得", "打得", "彎", f"往{sd}", f"向{sd}", sd, f"往{sd}轉", f"向{sd}轉",
                     f"{sd}轉", "方向盤打", "角度", "方向", "再轉"])
    has_dir = sd in verb
    r = R.random()
    if r < 0.5:  # 修飾 + 動詞 + 多／少 + 結尾：「再轉少一點」「稍微往左多一點」
        pre = R.choice(AMT_PRE)
        if verb.startswith("再") and pre.startswith("再"):
            pre = ""
        if R.random() < 0.3 and pre:  # 「轉再少一點」「往左再多一點」
            t = verb + pre + R.choice(AMOUNT[f]) + R.choice(AMT_TAIL)
        else:
            t = pre + verb + R.choice(AMOUNT[f]) + R.choice(AMT_TAIL)
        big = False
        if R.random() < 0.15:
            t = R.choice(AMT_PRE) + verb + R.choice(AMOUNT[f]) + R.choice(["很多", "超多", "非常多"])
            big = True
        return t, has_dir, big
    if r < 0.75:  # 比較：「向左更多」「轉更少」「再更大一點」
        t = R.choice(["", "", "再", "還要", "可以"]) + verb + R.choice(AMOUNT_CMP[f]) + R.choice(["", "", "一點", "些", "一點點"])
        return t, has_dir, False
    # 抱怨：「轉太少」「打得有點太大」「角度還是不夠」
    deg = R.choice(["太", "太", "有點太", "還是太", "好像太", "也太", "實在太"])
    too = R.choice(TOO[f])
    t = R.choice(["", "", "你", "剛剛", "還是", "這樣"]) + verb + (("還" if R.random() < 0.5 else "") + too if too == "不夠" else deg + too) \
        + R.choice(["", "", "了", "啦", "喔", "了啦", "欸"])
    return t, has_dir, False


def c_fix(first, force=None):
    lab = blank()
    lab["kind"] = "fix"
    side = R.choice(["left", "right"])
    sd = SIDE[side]
    choices = [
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
        ("back", ["回來", "回去", "回原車道", "回原本的車道", "回中間", "可以回來了", "回來吧", "回原位",
                  "回到原本的位置", "回本來那邊", "靠回來", "移回來", "回原來的線", "回來了", "好回來",
                  "可以回去了", "回到中間", "回車道"], []),
    ]
    f, words, big = R.choice([c for c in choices if force is None or c[0] in force])
    lab["fix"] = f
    if f in ("earlier", "later") and R.random() < 0.6:
        if HIST and R.random() < 0.3:
            r = ref_fix(f, lab)
            if r:
                return r
        t = timing_fix(f, sd)
        if sd in t:
            lab["dir"] = side
        return t, lab, []
    if f in ("tighter", "looser") and R.random() < 0.2:
        return change_fix(f), lab, []
    if f in ("tighter", "looser") and R.random() < 0.65:
        if HIST and R.random() < 0.3:
            r = ref_fix(f, lab)
            if r:
                return r
        t, has_dir, is_big = amount_fix(f, sd)
        if is_big:
            lab["fix_size"] = "big"
        if has_dir:
            lab["dir"] = side
        return t, lab, []
    if f in COMPLAINT and R.random() < 0.35:
        words = [complaint(f)]
        big = []
    if f in REF_FIX and HIST and R.random() < 0.5:
        r = ref_fix(f, lab)
        if r:
            return r
    if big and R.random() < 0.3:
        lab["fix_size"] = "big"
        t = R.choice(big)
    else:
        t = R.choice(words)
    if sd in t and SIDE["left" if side == "right" else "right"] not in t:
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
    if not first and R.random() < 0.3:  # 「右90，慢慢的」：補充怎麼轉（單獨講「慢慢的」= 減速）
        lab["mod"] = "none"
        lab["manner"] = R.choice(["gentle", "sharp"])
        return R.choice(MANNER_TAIL[lab["manner"]]), lab, []
    return R.choice(words), lab, []


def c_dist(first):
    lab = blank()
    lab["kind"] = "dist"
    slots = []
    d = rand_dist()
    n = num(d, "dist", slots)
    return pick(f"{n}後", f"再{n}", f"{n}公尺後", f"大概{n}後", f"{n}米之後", f"{n}公尺", f"{n}米",
                f"在{n}公尺後", f"{n}", f"距離{n}"), lab, slots


SLOW_WORDS = ["慢一點", "減速", "收油", "慢點", "放慢", "開慢一點", "太快了", "鬆油門", "放油", "油收一點",
              "慢慢", "慢慢的", "慢慢走", "給我慢慢", "慢慢跑", "輕踩油門"]
AMBIG_SLOW = {"慢慢", "慢慢的", "給我慢慢"}  # 接在指令後面是「怎麼轉」，只在句首當減速

NEG_PRE = ["不要", "不需要", "不用", "別", "不必", "先不要", "不要再", "不要", "不需要", "不用", "別", "沒有要", "我沒要", "不想", "我不要", "用不著",
           "沒必要", "不可以", "不能", "千萬不要", "不准", "不需要再", "你不要", "先別", "沒說要", "不用再"]
NEG_POST = ["不需要了", "就不用了", "免了", "就算了", "先不要", "就不要了", "可以不用", "不用了", "就別了", "沒必要",
            "就免了", "不需要", "不要啦"]


def neg_target(kind, side, angle):
    """說不要的指令對得上清單裡哪一條：同種類、同方向（兩邊都有明講角度但不同 = 不是那條），有好幾條取最近的。
    回傳清單編號字串，對不上 = "0"。"""
    for i in range(len(HIST) - 1, -1, -1):
        h = HIST[i]
        if h["kind"] != kind or h["dir"] != side:
            continue
        if kind == "corner" and angle is not None and h.get("angle_given") and h["angle"] != angle:
            continue
        return str(len(HIST) - i)
    return "0"


def c_neg(first):
    """「不需要向左一點」「別靠右」「左轉就免了」：說不要做某個指令（否定由模型學，不是關鍵字）。
    清單裡有對得上的 → 取消那條；沒有 → target 0（什麼都不做）。"""
    for _ in range(10):
        fn = R.choices([c_corner, c_lane, c_pass], [0.6, 0.3, 0.1])[0]
        t, inner, slots = fn(False)
        if inner["kind"] not in ("corner", "lane", "pass") or inner["dir"] == "none" or inner["edit"] != "new":
            continue
        if any(w in t for w in ("不要", "別", "不用", "不能")):  # 「不要切」「不用回來」：裡面自己有否定，包起來會雙重否定
            continue
        if R.random() < 0.7:
            t = R.choice(NEG_PRE) + t
        else:
            t = t + R.choice(["", "", "的話", "那個"]) + R.choice(NEG_POST)
        lab = dict(blank(), kind="fix", fix="cancel", dir=inner["dir"], when=inner["when"])
        side = 1 if inner["dir"] == "left" else -1
        angle = next((v for v, r in slots if r == "angle"), None)
        if angle is None and inner["angle_word"] != "none":
            angle = int(inner["angle_word"])
        if first and R.random() < 0.5:
            # 一半讓清單裡有那條（說「不要」最常是在取消剛講的）；只在第一段做，後面段落挑的編號才不會跑掉
            global HIST
            h = {"kind": inner["kind"], "dir": side, "angle": 90, "angle_given": True, "amount": 0.0,
                 "in": 0 if R.random() < 0.25 else rand_dist()}
            if inner["kind"] == "corner":
                h["angle"] = angle if angle is not None else R.choice([10, 30, 45, 60, 90, 90])
                h["angle_given"] = angle is not None or R.random() < 0.5
            elif inner["kind"] == "lane":
                h["amount"] = R.choice([1.5, 3.0, 3.0, 5.0])
                h["temp"] = inner["lane_hold"] == "temp"
            HIST.insert(R.randint(max(0, len(HIST) - 2), len(HIST)), h)
            HIST = HIST[-schema.MAX_HISTORY:]
        lab["target"] = neg_target(inner["kind"], side, angle)
        return t, lab, slots
    return c_corner(first)


def c_turn_lot(first):
    """「往右轉很多」：正在往那邊轉 = 再多很多（修正，很多）；沒有 = 新的轉彎（沒講角度 = 90）。
    使用者決定（12/14）。只在第一段做（要改清單）。"""
    global HIST
    side = R.choice(["left", "right"])
    sd = SIDE[side]
    d = 1 if side == "left" else -1
    lot = R.choice(["很多", "很多", "超多", "非常多", "多很多", "很大", "一大圈"])
    pre = R.choice(["", "", "", "現在", "馬上", "給我", "那就"])
    t = pre + wpick([(f"往{sd}轉{lot}", 3), (f"向{sd}轉{lot}", 3), (f"{sd}轉{lot}", 2), (f"往{sd}{lot}", 1.5),
                     (f"向{sd}{lot}", 1), (f"方向盤往{sd}打{lot}", 0.7), (f"往{sd}打{lot}", 0.7)])
    if first and R.random() < 0.5:  # 讓清單裡有一條正在往那邊轉的
        HIST.insert(R.randint(max(0, len(HIST) - 1), len(HIST)),
                    {"kind": "corner", "dir": d, "angle": R.choice([20, 45, 90, 90]), "angle_given": R.random() < 0.4,
                     "amount": 0.0, "in": 0})
        HIST = HIST[-schema.MAX_HISTORY:]
    act = [i for i, h in enumerate(HIST) if h["kind"] == "corner" and h["dir"] == d and h["in"] == 0]
    lab = blank()
    if act:
        lab.update(kind="fix", fix="tighter", fix_size="big", dir=side, target=str(len(HIST) - act[-1]))
    else:
        lab.update(kind="corner", dir=side, when="now" if pre in ("現在", "馬上") else "none")
    return t, lab, []


KINDS = [
    (c_corner, 30), (c_lane, 14), (c_pass, 6), (c_fix, 9), (c_mod, 3),
    (lambda f: c_simple("straight", ["直線", "直的", "全油", "踩到底", "直線全速", "直路", "全速"]), 3),
    (lambda f: c_simple("brake", ["煞車", "煞", "急煞", "煞煞煞", "踩煞車", "快煞車", "剎",
                                   "重煞", "用力煞", "大力踩煞車", "煞到底", "狠狠煞"]), 4),
    (lambda f: c_simple("slow", [w for w in SLOW_WORDS if f or w not in AMBIG_SLOW]), 4),
    (lambda f: c_simple("stop", ["停車", "停下來", "停", "停下", "先停"]), 2),
    (lambda f: c_simple("go", ["出發", "衝", "加速", "快一點", "走吧", "開車", "繼續", "快點", "催下去", "快", "油門踩下去", "全力加速", "GO",
                                "快速前進", "快速衝過去", "迅速加速", "用力踩油門", "大力催"]), 4),
    (lambda f: c_simple("chat", ["對", "對啊", "對對", "沒錯", "是", "是的", "嗯嗯", "對對對", "沒錯沒錯", "嗯對",
                                 "讚", "好險", "你很爛欸", "哈哈", "加油", "不錯喔", "嗯", "好", "那個", "怎麼辦",
                                 "我看不到", "這什麼路", "太神啦", "OK", "好喔", "厲害", "蛤", "等等我想一下",
                                 "這台車好難開", "幹", "好像不太對", "你在幹嘛",
                                 "靠北", "靠夭", "你在搞什麼", "完了啦", "哇", "天啊", "還行", "好恐怖"]), 6),
]
# 帶「轉／彎／路」但不是指令的閒聊（評論、感想、開玩笑）
CHAT_SUBJ = ["這個彎", "那個彎", "這段彎道", "這彎道", "剛剛那個彎", "這條路", "這段路", "前面的彎", "這邊的彎",
             "這些彎", "彎道", "這種彎", "剛剛轉彎"]
CHAT_PRED = ["好難", "好可怕", "很漂亮", "超刺激", "不好開", "好帥", "好多", "太多了吧", "有夠多", "很爽", "好扯",
             "很難抓", "看不清楚", "好陡", "好窄", "嚇死我", "超好玩", "很考驗人", "真的很煩", "很恐怖"]
CHAT_TURNY = ["彎好多喔", "轉到頭暈", "一直轉好累", "你轉得很漂亮", "轉得好", "轉彎好帥", "我不會報彎啦",
              "等等再報給你", "我在看地圖", "要轉我會跟你說", "你轉彎都很穩", "彎彎曲曲的", "怎麼都是彎",
              "方向感好差", "我分不清左右", "左右我搞混了", "這路線好繞", "轉來轉去的", "到底要轉幾次",
              "你方向盤握好", "轉彎技術不錯", "我也不知道往哪", "隨便你轉", "你自己看著辦", "哪邊都可以吧"]


def c_chat_turny(first):
    lab = blank()
    lab["kind"] = "chat"
    if R.random() < 0.5:
        return R.choice(CHAT_SUBJ) + R.choice(["", "", "真的", "也"]) + R.choice(CHAT_PRED), lab, []
    return R.choice(CHAT_TURNY), lab, []


KINDS.append((c_chat_turny, 4))
KINDS.append((c_neg, 3))
KINDS.append((lambda f: c_fix(f, force=("tighter", "looser")), 4))
KINDS.append((lambda f: c_fix(f, force=("earlier", "later")), 3))  # 「更早入彎」「晚一點轉」
KINDS.append((lambda f: c_turn_lot(f) if f else c_corner(f), 2))  # 玩家最常講的修正：多一點／少一點
FILL_END = ["", "", "", "喔", "啦", "！", "欸", "吧"]


REF_REPLACE = ["{d}改成", "把{d}改成", "{d}換成", "把{d}換成", "{d}改", "{d}不要了改成"]


def ref_replace():
    """「把左45改成右45」：切成「把左45改成」（取消清單第 k 條）+「右45」（取代）。"""
    pt = pick_target(("corner", "lane", "pass"))
    if not pt:
        return None
    slots = []
    d = ref_desc(pt[0], slots)
    if not d:
        return None
    lab = dict(blank(), kind="fix", fix="cancel", target=pt[1])
    n = HIST[pt[0]]
    if "左" in d or "右" in d:
        lab["dir"] = "left" if n["dir"] > 0 else "right"
    fn = R.choices([c_corner, c_lane, c_pass], [0.7, 0.2, 0.1])[0]
    for _ in range(10):
        t2, lab2, slots2 = fn(False)
        if lab2["edit"] == "new" and lab2["dir"] != "none":
            break
    else:
        return None
    lab2["edit"] = "replace"
    return [(R.choice(REF_REPLACE).format(d=d), lab, slots), (t2, lab2, slots2)]


# 正在轉的時候說這些 = 停在這個角度（打直）；沒在轉的時候「好／OK」是閒聊
ENOUGH = ["好", "好了", "夠了", "可以了", "OK", "好喔", "可以", "就這樣", "這樣就好", "停在這", "好好好", "好了好了",
          "夠了夠了", "好，夠了", "OK夠了", "好，停在這", "這樣可以", "可以可以", "好就這樣"]
ENOUGH_CHAT = {"好", "OK", "好喔", "可以"}  # 這幾個閒聊也會講

# 語音辨識常聽錯的字（真人錄音：「七十後」→「七十號」、「往左」→「網走／上左」、「向左」→「像左」）
ASR_NOISE = [(re.compile(r"(?<=[0-9零〇一二兩三四五六七八九十百])後"), ["號", "厚"]),
             (re.compile(r"往(?=[左右])"), ["網", "上", "忘"]),
             (re.compile(r"向(?=[左右])"), ["像", "上", "項"])]


def _turning():
    return any(h["kind"] == "corner" and h["in"] == 0 for h in HIST)


def asr_noise(text):
    for rx, subs in ASR_NOISE:
        if R.random() < 0.6:
            text = rx.sub(lambda m: R.choice(subs), text)
    return text


def utterance(asked=None):
    """回傳 (文字, 子句們, 切點)：切點 = 原文裡第 2、3… 段開始的位置。"""
    text, parts, cuts = _utterance(asked)
    if R.random() < 0.12:
        text = asr_noise(text)  # 同樣長度、同樣的數字，切開和標籤都不變
    return text, parts, cuts


def _join(pieces, seps):
    """pieces 用 seps（長度少 1）串起來，回傳 (文字, 切點)；分隔符算下一段的開頭。"""
    text, cuts = "", []
    for i, p in enumerate(pieces):
        if i:
            cuts.append(len(text))
            text += seps[i - 1]
        text += p
    return text, cuts


NUM_CHARS = set("0123456789" + pre.CN_CHARS)


def asr_comma(t):
    """語音辨識會在停頓的地方亂加逗號（「等一下，左轉」「八十後向右，九十」）：同一段裡隨便一個地方插一個。"""
    pos = [i for i in range(1, len(t)) if not (t[i - 1] in NUM_CHARS and t[i] in NUM_CHARS)]
    if not pos:
        return t
    i = R.choice(pos)
    return t[:i] + R.choice(["，", "，", " ", "。"]) + t[i:]


def _utterance(asked=None):
    global HIST
    HIST = rand_hist()
    if R.random() < 0.05:  # 正在轉的時候說「好／夠了」
        if not _turning():
            # 遊戲裡「向左」沒講角度是一直轉到說「好」：清單上寫「左轉，正在做」（沒有角度），所以一半這樣
            HIST.append({"kind": "corner", "dir": R.choice([1, -1]), "angle": R.choice([20, 20, 30, 45, 60, 90]),
                         "angle_given": R.random() < 0.5, "amount": 0.0, "in": 0})
            HIST = HIST[-schema.MAX_HISTORY:]
        lab = dict(blank(), kind="fix", fix="straighten")
        t = R.choice(ENOUGH)
        return t + R.choice(FILL_END), [(t, lab, [])], []
    if HIST and R.random() < 0.07:
        parts = ref_replace()
        if parts:
            sep = R.choice(["", "", " ", "，"])
            text, cuts = _join([t for t, _, _ in parts], [sep] * (len(parts) - 1))
            return text + R.choice(FILL_END), parts, cuts
    if HIST and R.random() < 0.12:  # 只講「修正哪一條」
        f = R.choices(list(REF_FIX), [0.35, 0.1, 0.14, 0.14, 0.13, 0.14])[0]
        r = ref_fix(f, dict(blank(), kind="fix", fix=f))
        if r:
            return r[0] + R.choice(FILL_END), [r], []
    if asked and R.random() < 0.6:
        parts = c_answer(asked)
        sep = R.choice([" ", "，"])
        text, cuts = _join([t for t, _, _ in parts], [sep] * (len(parts) - 1))
        return text + R.choice(FILL_END), parts, cuts
    n = R.choices([1, 2, 3], [0.6, 0.3, 0.1])[0]
    parts = []
    for i in range(n):
        fn = R.choices([k for k, _ in KINDS], [w for _, w in KINDS])[0]
        if i == 0 and fn is c_dist:
            continue
        parts.append(fn(i == 0))
    # 「先往左靠，等等再回來」：第二段補充「暫時」（kind = mod，lane_hold = temp）
    if parts and parts[-1][1]["kind"] == "lane" and parts[-1][1]["lane_hold"] == "stay" and R.random() < 0.15:
        back = R.choice(["等等再回來", "過了再回來", "等一下回來", "待會回來", "再回來", "過去再回原車道",
                         "一會兒就回來", "等下再回去", "過了就回來"])
        t0, l0, s0 = parts[-1]
        if R.random() < 0.5 and not t0.startswith("先"):
            parts[-1] = ("先" + t0, l0, s0)
        parts.append((back, dict(blank(), kind="mod", lane_hold="temp"), []))
    if _turning():  # 正在轉的時候，閒聊的「好／OK」= 停在這個角度
        parts = [(t, dict(blank(), kind="fix", fix="straighten"), sl) if lab["kind"] == "chat" and t in ENOUGH_CHAT
                 else (t, lab, sl) for t, lab, sl in parts]
    # 只有距離的子句放在轉彎前面或後面（「一百後，左90」「左45，一百後」「右90 100」）
    last = parts[-1] if parts else None
    if last and last[1]["kind"] == "corner" and last[1]["dir"] != "none" and not any(r == "dist" for _, r in last[2]):
        if R.random() < 0.15:
            parts.append(c_dist(False))
    if parts and parts[0][1]["edit"] == "replace" and R.random() < 0.3:
        parts.insert(0, (R.choice(["不是", "不對", "錯了", "不是啦"]), dict(blank(), kind="fix", fix="cancel"), []))
    # 「煞車後往左轉」「減速之後右轉」「加速完再靠左」：先做一個命令，做完再轉／平移
    force_after = False
    if parts and parts[0][1]["kind"] in ("corner", "lane") and parts[0][1]["dir"] != "none" \
            and parts[0][1]["edit"] == "new" and R.random() < 0.07:
        k, words = R.choice([("brake", ["煞車", "急煞", "踩煞車", "用力煞", "煞", "重煞", "快煞車"]),
                             ("slow", ["減速", "慢一點", "放慢", "收油", "開慢一點", "減速一下"]),
                             ("go", ["加速", "催油門", "踩油門", "加速一下"])])
        parts.insert(0, (R.choice(["", "", "先"]) + R.choice(words), dict(blank(), kind=k), []))
        force_after = True
    pieces, seps = [], []
    for i, (t, lab, slots) in enumerate(parts):
        if i > 0:
            prev_kind = parts[i - 1][1]["kind"]
            j = wpick([("，", 5), (" ", 2), ("然後", 2), ("再來", 0.5), ("接著", 0.5), ("、", 0.5), ("接下來", 0.3),
                       ("之後", 0.3), ("。", 0.5), ("", 0.5)])
            if prev_kind in ("brake", "slow", "go", "stop", "straight") and not pieces[-1].rstrip()[-1:].isdigit() \
                    and (R.random() < 0.35 or (force_after and i == 1)):  # 「煞車後往左轉」「減速之後右轉」：做完前一個再做這個
                j = R.choice(["後", "後", "之後", "以後", "完", "完再"])
                pieces[-1] = pieces[-1].rstrip("".join(FILL_END) + " ")  # 「煞車喔後」不自然
            if lab["kind"] == "corner" and prev_kind == "corner":
                j = wpick([("，", 3), ("接", 3), ("然後", 1), ("", 1.5 if t[0] in "左右" else 0), (" ", 1)])
            seps.append(j)
        if R.random() < 0.1:
            t = asr_comma(t)
        pieces.append(t + R.choice(FILL_END))
    text, cuts = _join(pieces, seps)
    return text, parts, cuts


def _clauses(text, parts, cuts):
    """(讀過數字的整句, 子句們, 切點)；切點落在數字中間、切出來的段數不對 → None。"""
    t, pos = pre.read(text)
    new = [pos[c] for c in cuts]
    if any(c <= 0 for c in new):
        return None
    clauses = pre.split_at(t, new)
    if len(clauses) != len(parts):
        return None
    return t, clauses, new


def split_row(t, cuts, neg=6):
    """切句的訓練列：切點（和它前後只隔著空白、標點的位置）= 要切；其他候選隨機挑幾個＋標點旁邊的 = 不切。"""
    cands = pre.candidates(t)
    yes = set()
    for c in cuts:
        a, b = c, c
        while a > 0 and t[a - 1] in pre.EDGE:
            a -= 1
        while b < len(t) and t[b] in pre.EDGE:
            b += 1
        yes |= {i for i in cands if a <= i <= b}
    no = [i for i in cands if i not in yes]
    near_punct = [i for i in no if t[i - 1] in pre.EDGE or t[i] in pre.EDGE]
    pick = set(near_punct) | set(R.sample(no, min(neg, len(no))))
    ask = sorted(yes | pick)
    if not ask:
        return None
    return {"state": schema.split_state(t), "questions": schema.split_questions(t, ask),
            "expected": {f"cut{i}": i in yes for i in ask}}


def to_rows(text, parts, cuts, asked=None, hist=None):
    """切開後對得上才回傳 rows；對不上回傳 None。"""
    r = _clauses(text, parts, cuts)
    if r is None:
        return None
    utt, clauses, new = r
    rows = []
    sr = split_row(utt, new)
    if sr:
        rows.append(sr)
    for c, (_, lab, slots) in zip(clauses, parts):
        if [n.value for n in c.numbers] != [v for v, _ in slots]:
            return None
        if len(slots) > schema.MAX_NUMBERS:
            return None
        exp = dict(lab)
        for i, (_, role) in enumerate(slots):
            exp[f"n{i}"] = role
        # 只訓練跟這種指令有關的題目（組 actions 時其他題目的答案不會用到），訓練量少一半
        keys = schema.relevant(lab["kind"], c)
        qs = schema.questions(c)
        rows.append({"state": schema.state(c, utt, asked, hist), "questions": {k: qs[k] for k in keys},
                     "expected": {k: exp[k] for k in keys}})
    return rows


def gold_actions(text, parts, cuts):
    clauses = _clauses(text, parts, cuts)[1]
    answers = []
    for c, (_, lab, slots) in zip(clauses, parts):
        a = {k: (v, 1.0) for k, v in lab.items()}
        for i, (_, role) in enumerate(slots):
            a[f"n{i}"] = (role, 1.0)
        answers.append(a)
    return schema.assemble(clauses, answers)


def find_conflicts(rows):
    """同一段話（單獨講、車手沒在問）卻標了不同答案 → 產生器自己矛盾。target 看清單，不算。"""
    seen = {}
    for r in rows:
        st = r["state"]
        if "這段" not in st or st["車手剛問"] != schema.ASKED[None] or st["這段"] != st["整句"]:
            continue
        seg = st["這段"].rstrip("喔啦！欸吧 ")
        for k, v in r["expected"].items():
            if k == "target":
                continue
            seen.setdefault((seg, k), Counter())[v] += 1
    return {key: dict(c) for key, c in seen.items() if len(c) > 1}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--n", type=int, default=12000, help="幾句話")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--out", required=True)
    ap.add_argument("--utterances", help="另外存整句和標準答案（評測用）")
    ap.add_argument("--asked", type=float, default=0.25, help="多少比例的句子是在車手問了問題之後說的")
    ap.add_argument("--strict", action="store_true", help="標籤有矛盾就失敗")
    args = ap.parse_args()
    R.seed(args.seed)
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    ok = bad = 0
    bad_examples = []
    utt_f = open(args.utterances, "w") if args.utterances else None
    all_rows = []
    with out.open("w") as f:
        while ok < args.n:
            asked = R.choice(["dir", "dist"]) if R.random() < args.asked else None
            text, parts, cuts = utterance(asked)
            if not parts:
                continue
            rows = to_rows(text, parts, cuts, asked, HIST)
            if rows is None:
                bad += 1
                if len(bad_examples) < 15:
                    bad_examples.append(text)
                continue
            ok += 1
            all_rows += rows
            for r in rows:
                f.write(json.dumps(r, ensure_ascii=False) + "\n")
            if utt_f:
                utt_f.write(json.dumps({"text": text, "asked": asked, "history": HIST,
                                        "gold": gold_actions(text, parts, cuts)}, ensure_ascii=False) + "\n")
    print(f"{ok} 句收下，{bad} 句數字對不上（{bad / (ok + bad):.1%}）")
    for t in bad_examples:
        print("  對不上：", t, "→", pre.read(t)[0])
    conflicts = find_conflicts(all_rows)
    print(f"標籤矛盾：{len(conflicts)} 組")
    for (seg, k), c in sorted(conflicts.items(), key=lambda kv: -sum(kv[1].values()))[:20]:
        print(f"  矛盾：「{seg}」 {k} {c}")
    if conflicts and args.strict:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
