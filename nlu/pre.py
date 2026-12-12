"""規則前處理：正規化、讀數字、切成子句。不判斷語意（語意交給 Laya）。

一句話 → [Clause]，每個子句帶著它裡面的數字（值與位置）。
例：「一百後左九十接右四五」→ 「100後左90」「接右45」，數字 [100, 90]、[45]。
"""

import re
from dataclasses import dataclass, field

CN_DIGIT = {"零": 0, "〇": 0, "一": 1, "二": 2, "兩": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9}
CN_CHARS = "零〇一二兩两三四五六七八九十百"
FULLWIDTH = str.maketrans("０１２３４５６７８９，。！？；：", "0123456789,.!?;:")

# 「一點」「一下」「一直」…裡的「一」不是數字
NOT_NUMBER_AFTER = "點点下些直樣起定邊半會側台個次"
RE_NUM = re.compile(rf"[0-9]+|[{CN_CHARS}]+")

# 子句分隔：標點、連接詞。「接」本身留在下一段開頭（表示緊接著）。
SEPARATORS = "，,。.、；;？?！!\n"
CONNECTORS = ("然後", "接著", "再來", "之後再", "接下來")
FILLERS = set("啦喔欸耶呀啊阿吧嘛哦呢嗯唷 ")
DIRS = "左右"


# 「不要轉了」「改直走」：全部取消（規則判斷，不問模型）；「改成右40」：後面的指令取代上一條
CLEAR_WORDS = ("不要轉", "別轉", "不轉了", "改直走", "直走", "全部取消", "都取消", "通通取消", "全取消")
# 「打直」：只停掉正在轉的彎
STRAIGHTEN_WORDS = ("打直", "拉直", "回正", "擺正", "轉正", "別再轉", "不要再轉", "停止轉", "停轉")
RE_REPLACE = re.compile(r"^(?:不是[，,]?\s*)?(?:改成|改為|換成|改)")


# 沒講數字的距離 → 固定預設值（和 game/note_parser.gd 的 VAGUE_DIST 一樣）
VAGUE_DIST = (("等一下", 100.0), ("等等", 100.0), ("待會", 100.0), ("再過去", 100.0),
              ("前面", 50.0), ("前方", 50.0), ("前頭", 50.0))
# 整句只有微調詞（和 game/note_parser.gd 的 NUDGE_WORDS 一樣）
NUDGE_WORDS = (
    ("tighter", ("多轉一點", "轉多一點", "多一點", "多一些", "多點", "不夠")),
    ("looser", ("少轉一點", "轉少一點", "少一點", "少一些", "少點", "太多了", "太多")),
    ("later", ("遠一點", "遠一些", "遠點", "過去一點", "晚一點", "晚點")),
    ("earlier", ("近一點", "近一些", "近點", "早一點", "早點")),
)
NUDGE_BIG = {"tighter": "多很多", "looser": "少很多", "later": "遠很多", "earlier": "近很多"}
NUDGE_FILLER = "左右邊轉彎就才再後的要那個啦喔欸吧呀啊阿嘛哦一下，,。.！!？? "


def vague_dist(text):
    return next((d for w, d in VAGUE_DIST if w in text), None)


def nudge(text):
    """整句只有微調詞 →「多一點」「遠一點後才右轉」→ [fix...]（「很多」放兩次）；不是就回傳 []。"""
    rest, out = text.strip(), []
    for fix, words in NUDGE_WORDS:
        n = 0
        if NUDGE_BIG[fix] in rest:
            rest, n = rest.replace(NUDGE_BIG[fix], " "), 2
        for w in words:
            if w in rest:
                rest, n = rest.replace(w, " "), max(n, 1)
        out += [{"type": "fix", "fix": fix}] * n
    for ch in NUDGE_FILLER:
        rest = rest.replace(ch, "")
    return out if not rest else []


def edit_intent(text: str):
    """回傳 ("straighten", text)、("clear", text)、("replace", 去掉「改成」的 text) 或 (None, text)。"""
    t = text.strip()
    if any(w in t for w in STRAIGHTEN_WORDS):
        return "straighten", t
    if any(w in t for w in CLEAR_WORDS):
        return "clear", t
    m = RE_REPLACE.match(t)
    if m:
        return "replace", t[m.end():]
    return None, t


@dataclass
class Number:
    value: int
    start: int  # 在子句文字中的位置
    end: int
    raw: str


@dataclass
class Clause:
    text: str  # 正規化後的子句（數字已換成阿拉伯數字）
    numbers: list = field(default_factory=list)
    excl: bool = False  # 用驚嘆號結尾


def cn_number(s: str) -> int:
    """「一百五」→150、「兩百」→200、「五十」→50、「四五」→45、「一五零」→150、「80」→80。"""
    if s.isdigit():
        return int(s)
    if "十" not in s and "百" not in s:
        # 逐位讀：「四五」= 45、「九零」= 90
        v = 0
        for ch in s:
            v = v * 10 + CN_DIGIT[ch]
        return v
    total, cur, last_unit = 0, -1, 1
    for ch in s:
        if ch == "十":
            total += (cur if cur >= 0 else 1) * 10
            cur, last_unit = -1, 10
        elif ch == "百":
            total += (cur if cur >= 0 else 1) * 100
            cur, last_unit = -1, 100
        elif ch in "零〇":
            cur, last_unit = -1, 10  # 「一百零五」的五是個位
        else:
            cur = CN_DIGIT[ch]
    if cur >= 0:
        total += cur * (last_unit // 10 if last_unit > 1 else 1)
    return total


def normalize(text: str) -> str:
    t = text.strip().translate(FULLWIDTH)
    t = t.replace("剎車", "煞車")
    for w in CONNECTORS:
        t = t.replace(w, "，")
    return t


def _numbers_to_arabic(s: str) -> str:
    """子句裡的中文數字換成阿拉伯數字（模型看到的文字比較一致）。"""
    out, pos = [], 0
    for m in RE_NUM.finditer(s):
        raw = m.group()
        if raw.isdigit():
            continue
        nxt = s[m.end():m.end() + 1]
        if raw == "一" and nxt and nxt in NOT_NUMBER_AFTER:
            continue
        if raw in ("兩", "两", "二") and nxt in ("邊", "側", "台", "個"):
            continue
        out.append(s[pos:m.start()])
        out.append(str(cn_number(raw)))
        pos = m.end()
    out.append(s[pos:])
    return "".join(out)


def _find_numbers(s: str) -> list:
    return [Number(int(m.group()), m.start(), m.end(), m.group()) for m in re.finditer(r"[0-9]+", s)]


def _split_by_dirs(s: str) -> list:
    """一段裡有好幾個方向字（「右90左45」）時切開；「左左左」這種中間沒東西的不切。

    方向字前面緊接的距離（「右90 80左45」的 80、「左90 100後右45」的 100後）算下一段的。
    """
    idx = [i for i, ch in enumerate(s) if ch in DIRS]
    if len(idx) < 2:
        return [s]
    cuts = []
    for a, b in zip(idx, idx[1:]):
        between = s[a + 1:b]
        if not any(ch not in FILLERS and ch not in "邊側" for ch in between):
            continue
        # 第二個方向字前面的「靠／往／偏／從…」和距離一起歸到下一段
        k = b
        while k > a + 1 and s[k - 1] in "靠往偏移從轉向打邊側 ":
            k -= 1
        m = re.search(r"(?:再\s*)?[0-9]+\s*(?:公尺|米|m)?\s*(?:之後|以後|後|過)?\s*$", s[a + 1:k])
        # 角度緊接方向字（「左90」）不能被當成下一段的距離：至少要留一個數字給前一段
        if m:
            head = s[a + 1:a + 1 + m.start()]
            if re.search(r"[0-9]", head) or re.search(r"(後|過)\s*$", m.group()) or m.group().startswith("再"):
                k = a + 1 + m.start()
        cuts.append(k)
    parts, pos = [], 0
    for c in cuts:
        parts.append(s[pos:c])
        pos = c
    parts.append(s[pos:])
    return [p for p in (x.strip() for x in parts) if p]


RE_PURE_DIST = re.compile(r"^(?:再|接|過|大概|前面)?(?:[0-9]+(?:公尺|米|m)?(?:之後|以後|後)?)?$")
RE_LEAD_NUM = re.compile(r"^[0-9]+(?![0-9]|\s*(?:公尺|米|m)?\s*(?:之後|以後|後))")


def _strip_fill(t: str) -> str:
    return "".join(ch for ch in t if ch not in FILLERS)


def _split_spaces(s: str) -> list:
    """空白也是分隔，但「100 右90」（只有距離）、「右 90」（只有角度）要黏回去。"""
    toks = [t for t in re.split(r"\s+", s) if t]
    out = []
    carry = ""
    for t in toks:
        a = _strip_fill(_numbers_to_arabic(t))
        if out and not carry and RE_LEAD_NUM.match(a) and re.search(r"[左右轉彎手邊靠移]$", _strip_fill(out[-1])):
            out[-1] += " " + t
            continue
        if RE_PURE_DIST.match(a):
            carry += t + " "
            continue
        out.append(carry + t)
        carry = ""
    if carry:
        out.append(carry.strip())
    return out


def split(text: str) -> list:
    t = normalize(text)
    t = re.sub(r"(?<![直連迎承^])接", "，接", t)
    segs, cur = [], ""
    for ch in t:
        if ch in SEPARATORS:
            if cur.strip():
                segs.append([cur.strip(), ch == "!"])
            elif ch == "!" and segs:
                segs[-1][1] = True
            cur = ""
        else:
            cur += ch
    if cur.strip():
        segs.append([cur.strip(), False])
    clauses = []
    for seg, excl in segs:
        for s in _split_spaces(seg):
            s = _numbers_to_arabic(s)
            for p in _split_by_dirs(s):
                if not _strip_fill(p).strip("再接著"):
                    continue  # 只剩連接詞（「再接右60」切開後的「再」）
                clauses.append(Clause(p, _find_numbers(p), excl))
    return clauses


if __name__ == "__main__":
    import sys
    for line in sys.argv[1:] or ["一百後左九十接右四五", "右90 80 左45", "左左左", "100後靠右然後從左邊超車",
                                 "往左一點", "一百五十公尺後右轉九十度，小心", "左90 100後右45", "兩邊都可以"]:
        print(line, "→", [(c.text, [n.value for n in c.numbers]) for c in split(line)])
