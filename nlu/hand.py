"""手寫訓練資料（nlu/hand/*.jsonl）→ Laya 訓練列。只轉換已標註的原句。

每行一句話（JSON）：
  {"t": "煞車｜後往左轉", "c": [{"kind": "brake"}, {"kind": "corner", "dir": "left"}]}
  {"t": "右轉很多", "h": "turn R ? @0", "c": [{"kind": "fix", "fix": "tighter", "fix_size": "big", "dir": "right"}]}
  {"t": "右", "q": "dir", "c": [{"kind": "answer", "dir": "right"}]}
  t  句子；「｜」標子句的分界（訓練時拿掉，只用來教切句）。連接詞（然後、接、後、，）放在下一段的開頭。
  h  之前還沒做完的指令（可省略），寫法同評測檔第四欄：舊 → 新，@N = 還有 N m，@0 = 正在做。
     例：「turn L ? @0」「lane R 4.5 @80; turn L 90 @150」
  q  車手剛問了什麼（可省略）：dir（左還是右？）、dist（什麼時候轉？）
  c  每個子句的答案（沒寫的題目用預設值）：
     kind  corner lane pass straight brake slow stop go fix answer mod dist chat
     dir   left right none                 angle_word  none 10 30 45 60 90 135 180
     lane_size  normal small big number    lane_hold   stay temp
     mod   none tightens opens dont_cut caution        manner  none gentle sharp
     fix   none cancel flip tighter looser earlier later straighten clear back
     fix_size  normal big                  when  none now ahead soon
     edit  new replace                     target  0 1 2 3
     nums  這段裡每個數字的角色（照出現順序）：dist angle meters other（數字由 pre.py 讀，中文數字也算）

  python nlu/hand.py                 檢查全部檔案，印出錯誤
  python nlu/hand.py --show FILE     每句組回指令（DSL）給人核對
  python nlu/hand.py --out data/nlu/train_hand.jsonl --dev data/nlu/dev_hand.jsonl   轉成訓練資料
"""
import argparse
import glob
import json
import random
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import dsl  # noqa: E402
import pre  # noqa: E402
import schema  # noqa: E402

HERE = Path(__file__).resolve().parent
DEFAULT = {"kind": "chat", "dir": "none", "angle_word": "none", "lane_size": "normal", "lane_hold": "stay",
           "mod": "none", "fix": "none", "fix_size": "normal", "when": "none", "edit": "new", "target": "1",
           "manner": "none"}
OPTIONS = {"kind": schema.KIND, "dir": schema.DIR, "angle_word": schema.ANGLE_WORD, "lane_size": schema.LANE_SIZE,
           "lane_hold": schema.LANE_HOLD, "mod": schema.MOD, "fix": schema.FIX, "fix_size": schema.FIX_SIZE,
           "when": schema.WHEN, "edit": schema.EDIT, "target": schema.TARGET, "manner": schema.MANNER}
CUT = "｜"


def _norm(s):
    """以模型看到的文字查重，另外忽略標點、空白、大小寫和常見語尾。"""
    text, _ = pre.read(s.replace(CUT, ""))
    return re.sub(r"[\s,.!?、;:~～喔啦欸吧]", "", text.casefold())


def test_sentences():
    """評測句（不能出現在訓練資料裡）。"""
    out = set()
    for f in glob.glob(str(HERE / "testset*.tsv")):
        for line in Path(f).read_text().splitlines():
            if line.startswith("#") or "\t" not in line:
                continue
            out.add(_norm(line.split("\t")[0]))
    return out


def parse_line(d):
    """回傳 (整句, 子句們, 切點, 每段答案, asked, history)；錯了丟 ValueError。"""
    if not isinstance(d, dict) or set(d) - {"t", "h", "q", "c"}:
        raise ValueError("每行只接受 t、h、q、c 欄位")
    if not isinstance(d["t"], str) or not isinstance(d.get("h", ""), str):
        raise ValueError("t、h 必須是字串")
    raw = d["t"]
    pieces = raw.split(CUT)
    text = "".join(pieces)
    if not text.strip():
        raise ValueError("空句子")
    cuts_raw, n = [], 0
    for p in pieces[:-1]:
        n += len(p)
        cuts_raw.append(n)
    clauses_lab = d["c"]
    if not isinstance(clauses_lab, list) or not all(isinstance(x, dict) for x in clauses_lab):
        raise ValueError("c 必須是子句答案的陣列")
    if len(clauses_lab) != len(pieces):
        raise ValueError(f"子句 {len(pieces)} 段，答案 {len(clauses_lab)} 組")
    asked = d.get("q")
    if asked not in (None, "dir", "dist"):
        raise ValueError(f"q 只能是 dir／dist：{asked}")
    hist = dsl.history(d.get("h"))
    if len(hist) != sum(bool(s.strip()) for s in d.get("h", "").split(";")):
        raise ValueError("h 只能放路書指令")
    if len(hist) > schema.MAX_HISTORY:
        raise ValueError("之前的指令最多 3 條")
    t, pos = pre.read(text)
    cuts = [pos[c] for c in cuts_raw]
    if not set(cuts).issubset(pre.candidates(t)):
        raise ValueError("切點落在數字中間、句首或句尾")
    clauses = pre.split_at(t, cuts)
    if len(clauses) != len(pieces):
        raise ValueError(f"切出來 {len(clauses)} 段（「｜」前後只有空白／標點？）")
    labs = []
    for i, (c, lab) in enumerate(zip(clauses, clauses_lab)):
        bad = set(lab) - set(DEFAULT) - {"nums"}
        if bad:
            raise ValueError(f"第 {i + 1} 段不認得的欄位 {bad}")
        if "kind" not in lab:
            raise ValueError(f"第 {i + 1} 段沒有 kind")
        full = dict(DEFAULT)
        full.update({k: str(v) for k, v in lab.items() if k != "nums"})
        for k, v in full.items():
            if v not in OPTIONS[k]:
                raise ValueError(f"第 {i + 1} 段 {k}={v} 不是選項（{'/'.join(OPTIONS[k])}）")
        nums = lab.get("nums", [])
        if not isinstance(nums, list):
            raise ValueError(f"第 {i + 1} 段 nums 必須是陣列")
        got = [x.value for x in c.numbers]
        if len(nums) != len(got):
            raise ValueError(f"第 {i + 1} 段「{c.text}」讀到數字 {got}，nums 寫了 {len(nums)} 個")
        for r in nums:
            if r not in schema.NUM_ROLE:
                raise ValueError(f"第 {i + 1} 段 nums 的 {r} 不是選項（dist/angle/meters/other）")
        if len(nums) > schema.MAX_NUMBERS:
            raise ValueError("一段最多 3 個數字")
        if int(full["target"]) > max(1, len(hist)):
            raise ValueError(f"第 {i + 1} 段 target={full['target']}，但之前的指令只有 {len(hist)} 條")
        if full["target"] == "0" and full["fix"] != "cancel":
            raise ValueError(f"第 {i + 1} 段只有取消才可指定 target 0")
        if full["kind"] == "fix" and full["fix"] == "none":
            raise ValueError(f"第 {i + 1} 段沒指定修正方式")
        if full["kind"] == "dist" and "dist" not in nums:
            raise ValueError(f"第 {i + 1} 段沒有距離數字")
        if full["kind"] == "lane" and (full["lane_size"] == "number") != ("meters" in nums):
            raise ValueError(f"第 {i + 1} 段 lane_size number 要搭配 meters")
        unused = set(lab) - {"nums"} - set(schema.relevant(full["kind"], c))
        if unused:
            raise ValueError(f"第 {i + 1} 段不會用到 {unused}")
        for j, r in enumerate(nums):
            full[f"n{j}"] = r
        labs.append(full)
    return t, clauses, cuts, labs, asked, hist


def split_row(t, cuts, rng, neg=6):
    """切句的訓練列（跟以前一樣的教法）：切點 = 要切；其他候選隨機幾個＋標點旁邊的 = 不切。"""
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
    near = [i for i in no if t[i - 1] in pre.EDGE or t[i] in pre.EDGE]
    ask = sorted(yes | set(near) | set(rng.sample(no, min(neg, len(no)))))
    if not ask:
        return None
    return {"state": schema.split_state(t), "questions": schema.split_questions(t, ask),
            "expected": {f"cut{i}": i in yes for i in ask}}


def to_rows(t, clauses, cuts, labs, asked, hist, rng):
    rows = []
    sr = split_row(t, cuts, rng)
    if sr:
        rows.append(sr)
    for c, lab in zip(clauses, labs):
        keys = schema.relevant(lab["kind"], c)
        qs = schema.questions(c)
        rows.append({"state": schema.state(c, t, asked, hist), "questions": {k: qs[k] for k in keys},
                     "expected": {k: lab[k] for k in keys}})
    return rows


def gold(clauses, labs):
    return schema.assemble(clauses, [{k: (v, 1.0) for k, v in lab.items()} for lab in labs])


def load(files):
    tests = test_sentences()
    good, errors, seen = [], [], {}
    for f in files:
        for ln, line in enumerate(Path(f).read_text().splitlines(), 1):
            line = line.strip()
            if not line or line.startswith("//"):
                continue
            where = f"{Path(f).name}:{ln}"
            try:
                d = json.loads(line)
                parsed = parse_line(d)
            except (ValueError, KeyError, TypeError, IndexError) as e:
                errors.append(f"{where}  {line[:80]}\n    → {type(e).__name__}: {e}")
                continue
            key = (_norm(d["t"]), schema.history_text(parsed[-1]), d.get("q"))
            if key[0] in tests:
                errors.append(f"{where}  「{d['t']}」和評測句一樣（評測句不能拿來訓練）")
                continue
            if key in seen:
                errors.append(f"{where}  「{d['t']}」與 {seen[key]} 的句子和情境重複")
                continue
            seen[key] = where
            good.append((where, d, parsed))
    return good, errors


def partition(good, rng):
    """同一句話的不同情境留在同一側，開發集約占 8%。"""
    groups = {}
    for item in good:
        groups.setdefault(_norm(item[1]["t"]), []).append(item)
    batches = list(groups.values())
    rng.shuffle(batches)
    train, dev = [], []
    for batch in batches:
        (dev if len(dev) < int(len(good) * 0.08) else train).extend(batch)
    return train, dev


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("files", nargs="*")
    ap.add_argument("--show", action="store_true", help="印出每句組回的指令")
    ap.add_argument("--out", help="訓練資料")
    ap.add_argument("--dev", help="另外留約 8% 句子當開發集（整句＋標準答案，eval.py --jsonl 用）")
    a = ap.parse_args()
    if a.dev and not a.out:
        ap.error("--dev 需要搭配 --out")
    if a.dev and Path(a.dev).resolve() == Path(a.out).resolve():
        ap.error("訓練集和開發集需要不同檔名")
    files = a.files or sorted(glob.glob(str(HERE / "hand" / "*.jsonl")))
    protected = {Path(f).resolve() for f in files} | set(HERE.glob("testset*.tsv"))
    if any(Path(p).resolve() in protected for p in (a.out, a.dev) if p):
        ap.error("輸出不可覆蓋手寫原稿或評測集")
    good, errors = load(files)
    for e in errors:
        print("錯：", e)
    print(f"{len(good)} 句可以用，{len(errors)} 句有錯（{len(files)} 個檔）")
    if a.show:
        for where, d, (t, clauses, cuts, labs, asked, hist) in good:
            ctx = (f"［問{asked}］" if asked else "") + (f"［之前 {d['h']}］" if d.get("h") else "")
            print(f"{where}\t{d['t']}{ctx}\t→ {dsl.show(gold(clauses, labs))}")
    if errors or not good:
        sys.exit(1)
    if a.out:
        rng = random.Random(0)
        train, dev = partition(good, rng) if a.dev else (good, [])
        rng.shuffle(train)
        for path in (a.out, a.dev):
            if path:
                Path(path).parent.mkdir(parents=True, exist_ok=True)
        n_rows = n_questions = 0
        with open(a.out, "w") as f:
            for _, _, p in train:
                for r in to_rows(*p, rng):
                    f.write(json.dumps(r, ensure_ascii=False) + "\n")
                    n_rows += 1
                    n_questions += len(r["expected"])
        print(f"訓練：{len(train)} 句、{n_rows} 列、{n_questions} 題 → {a.out}")
        if a.dev:
            with open(a.dev, "w") as f:
                for _, d, (t, clauses, cuts, labs, asked, hist) in dev:
                    f.write(json.dumps({"text": d["t"].replace(CUT, ""), "asked": asked, "history": hist,
                                        "gold": gold(clauses, labs)}, ensure_ascii=False) + "\n")
            print(f"開發集：{len(dev)} 句 → {a.dev}")


if __name__ == "__main__":
    main()
