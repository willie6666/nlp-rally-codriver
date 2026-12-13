"""短指令語言（DSL）↔ actions。給人寫標準答案、看結果用。

  turn L 90 @100       100 後左轉 90 度（距離從現在算）
  turn R 45 +0         同一句的上一條做完後，緊接著右轉 45（+N = 再 N m）
  turn R ? @0          右轉，沒講角度、沒講時機（= 現在）
  turn R 90 @-         沒有距離（只剩「改成…」會這樣：沿用被取代那條的開始點）
  turn ? 90 @0         沒講方向（L/R 寫成 ?，車手會問左還是右）
  turn L 90 @0 tightens caution   修飾語放最後
  turn R 40 @- replace 「改成右40」：取代上一條（任何路書都可以在最後加 replace）
  turn R ? @0 gentle   慢慢／輕輕（弧線放大）；sharp = 快速／用力／重（弧線縮小）
  lane L 3 @0          往左平移 3 m（也可以加 gentle／sharp）
  lane L 3 @0 temp     暫時往左平移 3 m，開一段自己回來
  pass R @0            從右超車
  straight             直線
  straight @100        100 後直線
  cmd brake_hard | cmd stop | cmd slow | cmd go
  fix cancel | fix flip | fix tighter | fix looser | fix earlier | fix later
  fix clear            全部取消（正在做的也停），直直開
  fix straighten       打直：只停掉正在轉的彎
  fix back             平移過去之後回到原本的位置（回來）
  fix cancel #2        改「之前的指令」清單裡第 2 條（#1 = 最近的，可省略）；replace 後面也可以加 #k
  answer R @50         回答車手的問題（只有有講的部分：answer R、answer @0）
  ask                  車手回問（左還是右？）
  chat                 閒聊
多條用「;」分開。

評測檔第四欄「之前的指令」也用這個寫（舊 → 新），@N = 離車子還有 N m（@0 = 正在做）。
"""


def _when(tok):
    if tok == "@-":
        return -1.0, False
    return float(tok[1:]), tok[0] == "+"


def parse(s):
    out = []
    for part in s.split(";"):
        t = part.split()
        if not t:
            continue
        k = t[0]
        target = next((int(x[1:]) for x in t if x.startswith("#")), None)
        t = [x for x in t if not x.startswith("#")]
        if k in ("turn", "lane", "pass", "straight"):
            rep = "replace" in t
            t = [x for x in t if x != "replace"]
            note = {"replace": rep, "kind": {"turn": "corner"}.get(k, k), "dir": 0, "angle": 90, "angle_given": True,
                    "mods": [], "dist": 0.0, "amount": 0.0, "after_prev": False}
            if k == "turn":
                note["dir"] = {"L": 1, "R": -1}.get(t[1], 0)
                if t[2] == "?":
                    note["angle_given"] = False
                else:
                    note["angle"] = int(t[2])
                note["dist"], note["after_prev"] = _when(t[3])
                note["mods"] = t[4:]
            elif k == "lane":
                note["dir"] = {"L": 1, "R": -1}.get(t[1], 0)
                note["amount"] = float(t[2])
                note["dist"], note["after_prev"] = _when(t[3])
                note["temp"] = "temp" in t[4:]
                note["mods"] = [x for x in t[4:] if x != "temp"]
            elif k == "pass":
                note["dir"] = {"L": 1, "R": -1}.get(t[1], 0)
                note["dist"], note["after_prev"] = _when(t[2])
            elif k == "straight" and len(t) > 1:
                note["dist"], note["after_prev"] = _when(t[1])
            if rep:
                note["target"] = 1 if target is None else target
            out.append({"type": "note", "note": note})
        elif k == "answer":
            a = {"type": "answer"}
            for x in t[1:]:
                if x in ("L", "R"):
                    a["dir"] = 1 if x == "L" else -1
                elif x.startswith("@"):
                    a["dist"] = float(x[1:])
            out.append(a)
        elif k == "cmd":
            out.append({"type": k, k: t[1]})
        elif k == "fix":
            fx = {"type": k, k: t[1]}
            if t[1] in ("cancel", "flip", "tighter", "looser", "earlier", "later"):
                fx["target"] = 1 if target is None else target
            out.append(fx)
        elif k == "ask":
            out.append({"type": "ask", "say": "左還是右？"})
        elif k == "chat":
            out.append({"type": "chat"})
        else:
            raise ValueError(f"看不懂的 DSL：{part!r}")
    return out


def history(s):
    """評測檔第四欄 → 給 schema.state 的 history（舊 → 新），@N 當成「還有 N m」。"""
    hist = []
    for x in parse(s or ""):
        if x["type"] == "note":
            n = dict(x["note"])
            n["in"] = max(n["dist"], 0.0)
            hist.append(n)
    return hist


def _w(n):
    d = n["dist"]
    if d < 0:
        return "@-"
    return ("+" if n["after_prev"] else "@") + f"{d:g}"


def show(actions):
    parts = []
    for x in actions:
        if x["type"] == "note":
            n = x["note"]
            side = "L" if n["dir"] > 0 else ("R" if n["dir"] < 0 else "?")
            if n["kind"] == "corner":
                ang = str(n["angle"]) if n["angle_given"] else "?"
                parts.append(" ".join([f"turn {side} {ang} {_w(n)}"] + list(n["mods"])))
            elif n["kind"] == "lane":
                parts.append(" ".join([f"lane {side} {n['amount']:g} {_w(n)}"] + list(n["mods"])
                                      + (["temp"] if n.get("temp") else [])))
            elif n["kind"] == "pass":
                parts.append(f"pass {side} {_w(n)}")
            else:
                parts.append("straight" if n["dist"] == 0 and not n["after_prev"] else f"straight {_w(n)}")
            if n.get("replace"):
                parts[-1] += " replace"
                if n.get("target", 1) != 1:
                    parts[-1] += f" #{n['target']}"
        elif x["type"] == "answer":
            p = ["answer"]
            if "dir" in x:
                p.append("L" if x["dir"] > 0 else "R")
            if "dist" in x:
                p.append(f"@{x['dist']:g}")
            parts.append(" ".join(p))
        elif x["type"] in ("cmd", "fix"):
            parts.append(f"{x['type']} {x[x['type']]}" + (f" #{x['target']}" if x.get("target", 1) != 1 else ""))
        else:
            parts.append(x["type"])
    return "; ".join(parts)
