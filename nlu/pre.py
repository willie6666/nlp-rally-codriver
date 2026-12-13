"""前處理：只做「抄寫」——全形轉半形、中文數字讀成阿拉伯數字。不判斷語意，也不切句。

切成子句由 Laya 決定（schema.split_questions：每個字和字之間問一題「這裡要不要切開」），
這裡只提供切點候選（數字中間不切）和照切點切開。
例：read("一百後左九十然後靠右") → "100後左90然後靠右"；Laya 說在「90｜然後」切 → 「100後左90」「然後靠右」。
"""

import re
from dataclasses import dataclass, field

CN_DIGIT = {"零": 0, "〇": 0, "一": 1, "二": 2, "兩": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9}
CN_CHARS = "零〇一二兩两三四五六七八九十百"
FULLWIDTH = str.maketrans("０１２３４５６７８９，。！？；：", "0123456789,.!?;:")

# 「一點」「一下」「一直」…裡的「一」不是數字
NOT_NUMBER_AFTER = "點点下些直樣起定邊半會側台個次口"
RE_NUM = re.compile(rf"[0-9]+|[{CN_CHARS}]+")

# 子句兩端去掉的：空白、標點（不判斷語意，只是不讓「，」「。」黏在子句頭尾）
EDGE = " \t\n，,。.、；;？?！!：:"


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


def read(text: str):
    """全形轉半形、中文數字換成阿拉伯數字。回傳 (文字, pos)：pos[i] = 原文第 i 個位置在新文字裡的位置
    （數字中間的位置是 -1）。「一點」「一下」「兩邊」這種不是數字的不換。"""
    t = text.translate(FULLWIDTH).replace("剎車", "煞車")
    out, pos, src = [], [], 0
    for m in RE_NUM.finditer(t):
        raw = m.group()
        nxt = t[m.end():m.end() + 1]
        if raw.isdigit() or (raw == "一" and nxt and nxt in NOT_NUMBER_AFTER) or (
                raw in ("兩", "两", "二") and nxt in ("邊", "側", "台", "個")):
            continue
        for ch in t[src:m.start()]:
            pos.append(len("".join(out)))
            out.append(ch)
        val = str(cn_number(raw))
        n0 = len("".join(out))
        pos += [n0] + [-1] * (len(raw) - 1)
        out.append(val)
        src = m.end()
    for ch in t[src:]:
        pos.append(len("".join(out)))
        out.append(ch)
    new = "".join(out)
    pos.append(len(new))
    # 頭尾空白去掉（位置跟著移）
    lead = len(new) - len(new.lstrip())
    stripped = new.strip()
    pos = [min(max(p - lead, 0), len(stripped)) if p >= 0 else -1 for p in pos]
    return stripped, pos


def candidates(t: str) -> list:
    """可以切的位置（第 i 個字前面）：每個字和字之間，數字中間除外。"""
    return [i for i in range(1, len(t)) if not (t[i - 1].isdigit() and t[i].isdigit())]


def split_at(t: str, cuts) -> list:
    """照切點切開；子句頭尾的空白、標點去掉，空的丟掉。"""
    clauses, pos = [], 0
    for c in sorted(set(cuts)) + [len(t)]:
        seg = t[pos:c]
        pos = c
        excl = seg.rstrip().endswith(("!", "！"))
        seg = seg.strip(EDGE)
        if seg:
            clauses.append(Clause(seg, _find_numbers(seg), excl))
    return clauses


def _numbers_to_arabic(s: str) -> str:
    return read(s)[0]


def _find_numbers(s: str) -> list:
    return [Number(int(m.group()), m.start(), m.end(), m.group()) for m in re.finditer(r"[0-9]+", s)]


if __name__ == "__main__":
    import sys
    for line in sys.argv[1:] or ["一百後左九十接右四五", "右90 80 左45", "往左一點", "兩邊都可以", " 一百五十公尺後，右轉九十度。"]:
        t, pos = read(line)
        print(line, "→", t, "候選切點", len(candidates(t)))
