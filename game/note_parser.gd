class_name NoteParser
extends RefCounted
## 規則式路書解析器（打字版，先拿來驗證玩法）。之後換成 System One 模型時，輸出格式不變。
##
## parse() 回傳 Array[Dictionary]，每個元素是：
##   {"type": "note", "note": PaceNote}
##   {"type": "cmd", "cmd": "brake_hard" | "stop" | "slow" | "go" | "nudge_left" | "nudge_right"}
##   {"type": "fix", "fix": "cancel" | "flip" | "tighter" | "looser"}
##   {"type": "chat"}（什麼都沒認出來）

const CN_DIGIT := {
	"零": 0, "〇": 0, "一": 1, "二": 2, "兩": 2, "两": 2, "三": 3, "四": 4,
	"五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
}
const FULLWIDTH := "０１２３４５６７８９"

## 沒講數字時，用詞來猜角度。依序比對，先比長的。
const ANGLE_WORDS := [
	["髮夾", 180], ["迴轉", 180], ["U彎", 180], ["U型", 180], ["掉頭", 180],
	["銳角", 135], ["很急", 135], ["超急", 135], ["非常急", 135],
	["直角", 90], ["急", 90],
	["微彎", 30], ["小彎", 30], ["很緩", 30], ["中彎", 60], ["緩", 45],
]
const ANGLE_MIN := 15  ## 方向後面的數字在這個範圍內才算角度
const ANGLE_MAX := 200
const MOD_WORDS := {
	"tightens": ["收緊", "越來越急", "會變急", "變急", "會收"],
	"opens": ["放寬", "越來越緩", "會變緩", "變緩", "打開"],
	"dont_cut": ["別切", "不要切", "不能切", "勿切"],
	"caution": ["小心", "注意", "危險"],
}
const FIX_WORDS := {
	"cancel": ["不是", "錯了", "取消", "算了", "講錯", "說錯"],
	"flip": ["反了", "相反", "另一邊", "反過來"],
	"tighter": ["更急", "再急", "急一點", "比較急", "轉多一點", "多轉", "角度大"],
	"looser": ["沒那麼急", "比較緩", "緩一點", "沒那麼慢", "轉少一點", "少轉", "角度小"],
}
const STRAIGHT_WORDS := ["直線", "直的", "直路", "平的", "全油", "踩到底", "全速"]
const CMD_WORDS := [
	["stop", ["停車", "停下", "停"]],
	["brake_hard", ["煞車", "煞", "剎"]],
	["slow", ["慢", "減速", "收油"]],
	["go", ["衝", "加速", "快一點", "快點", "出發", "開車", "走吧", "繼續"]],
]
const NUDGE_HINTS := ["一點", "一下", "靠", "偏"]
const FILLERS := ["啦", "喔", "欸", "耶", "呀", "啊", "阿", "吧", "嘛", "哦", "！", "!", " "]

static var _re_dir := RegEx.create_from_string("(左|右)")
static var _re_dirangle := RegEx.create_from_string("(左|右)(?:邊|側|手)?\\s*(?:([0-9]+|[零〇一二兩两三四五六七八九十百]+)(?![0-9]*\\s*(?:公尺|米|m|之後|以後|後|點|下|些))\\s*度?)?")
static var _re_num := RegEx.create_from_string("([0-9]+|[零〇一二兩两三四五六七八九十百]+)\\s*(公尺|米|m)?\\s*(之後|以後|後)?")


static func parse(text: String) -> Array:
	var out := []
	var pending_dist := -1.0
	var pending_into := false
	for seg in _segments(_normalize(text)):
		var s: String = seg["s"]
		if s.begins_with("接"):
			pending_into = true
			s = s.substr(1)
		if s.strip_edges().is_empty():
			continue

		var fix := _match_any(s, FIX_WORDS)
		if fix != "":
			out.append({"type": "fix", "fix": fix})
			continue

		if _has_any(s, STRAIGHT_WORDS) and _re_dir.search(s) == null:
			var n := PaceNote.new()
			n.kind = "straight"
			var d := _find_distance(s)
			n.dist = d if d > 0.0 else 100.0
			out.append({"type": "note", "note": n})
			continue

		var dirs := _re_dir.search_all(s)
		if dirs.is_empty():
			# 只有修飾語（「，小心」「，會收緊」）→ 補到前一條路書
			var mod := _match_any(s, MOD_WORDS)
			if mod != "" and not out.is_empty() and out[-1]["type"] == "note":
				var last: PaceNote = out[-1]["note"]
				if not last.has_mod(mod):
					last.mods.append(mod)
				continue
			var cmd := _match_cmd(s)
			if cmd != "":
				out.append({"type": "cmd", "cmd": cmd})
			else:
				var d := _find_distance(s)
				if d > 0.0:
					pending_dist = d  # 例如「一百後」，套到下一條路書
			continue

		# 「左左左」「右！」：只有方向字（加語助詞）→ 立即往那邊偏
		if _strip_fillers(s).replace("左", "").replace("右", "").replace("邊", "").is_empty():
			if seg["excl"] or dirs.size() >= 2 or _strip_fillers(s).length() <= 2:
				out.append({"type": "cmd", "cmd": "nudge_left" if dirs[0].get_string() == "左" else "nudge_right"})
				continue

		# 一段裡有好幾個方向（「右三左四」）→ 依方向字切開
		var subs: Array[String] = []
		for k in dirs.size():
			var a := 0 if k == 0 else dirs[k].get_start()
			var b := s.length() if k == dirs.size() - 1 else dirs[k + 1].get_start()
			subs.append(s.substr(a, b - a))
		for sub in subs:
			var r := _parse_corner(sub, seg["excl"])
			if r.has("cmd"):
				out.append({"type": "cmd", "cmd": r["cmd"]})
				continue
			var note: PaceNote = r["note"]
			if pending_into:
				note.mods.append("into")
				pending_into = false
			if note.dist < 0.0 and pending_dist > 0.0:
				note.dist = pending_dist
				pending_dist = -1.0
			# 寫在方向後面的距離（「右3 80 左4」）是到下一個彎的距離
			if r.has("trailing_dist"):
				pending_dist = r["trailing_dist"]
			out.append({"type": "note", "note": note})
	# 句尾剩下的距離（「左五 一百後」）給最後一條沒有距離的路書
	if pending_dist > 0.0:
		for k in range(out.size() - 1, -1, -1):
			if out[k]["type"] == "note" and out[k]["note"].kind == "corner":
				if out[k]["note"].dist < 0.0:
					out[k]["note"].dist = pending_dist
				break
	for a in out:
		if a["type"] == "note":
			a["note"].text = text
	if out.is_empty():
		out.append({"type": "chat"})
	return out


static func _parse_corner(sub: String, excl: bool) -> Dictionary:
	var m := _re_dirangle.search(sub)
	var dir := 1 if m.get_string(1) == "左" else -1
	var num_txt := m.get_string(2)
	var ang := -1
	if not num_txt.is_empty():
		var v := cn_number(num_txt)
		if v >= ANGLE_MIN and v <= ANGLE_MAX:
			ang = v
	var rest := sub.substr(0, m.get_start()) + " " + sub.substr(m.get_end())
	if ang < 0:
		ang = _angle_word(rest)
	# 沒有角度、有「一點／一下」→ 立即微調，不是路書
	if ang < 0 and _has_any(rest, NUDGE_HINTS) and _find_distance(rest) < 0.0:
		return {"cmd": "nudge_left" if dir > 0 else "nudge_right"}
	var note := PaceNote.new()
	note.dir = dir
	for key in MOD_WORDS:
		if _has_any(rest, MOD_WORDS[key]):
			note.mods.append(key)
	if ang > 0:
		note.angle = ang
	else:
		note.angle = 90
		note.angle_given = false
	var before := _find_distance(sub.substr(0, m.get_start()))
	var after := _find_distance(sub.substr(m.get_end()))
	note.dist = before
	if after > 0.0:
		return {"note": note, "trailing_dist": after}
	return {"note": note}


## 角度詞（先去掉修飾語，避免「越來越急」被當成「急」）。找不到回傳 -1。
static func _angle_word(s: String) -> int:
	var t := s
	for key in MOD_WORDS:
		for w in MOD_WORDS[key]:
			t = t.replace(w, " ")
	for pair in ANGLE_WORDS:
		if pair[0] in t:
			return pair[1]
	return -1


static func _match_cmd(s: String) -> String:
	for pair in CMD_WORDS:
		if _has_any(s, pair[1]):
			return pair[0]
	return ""


static func _match_any(s: String, table: Dictionary) -> String:
	for key in table:
		if _has_any(s, table[key]):
			return key
	return ""


static func _has_any(s: String, words: Array) -> bool:
	for w in words:
		if w in s:
			return true
	return false


static func _strip_fillers(s: String) -> String:
	var t := s
	for f in FILLERS:
		t = t.replace(f, "")
	return t


## 找距離：≥ 20 的數字，或帶「十／百／公尺／後」的數字。找不到回傳 -1。
static func _find_distance(s: String) -> float:
	for m in _re_num.search_all(s):
		var raw := m.get_string(1)
		var v := cn_number(raw)
		var unit := not m.get_string(2).is_empty() or not m.get_string(3).is_empty() or "十" in raw or "百" in raw
		if v > 0 and (v >= 20 or unit):
			return float(v)
	return -1.0


## 「一百五」→150、「兩百」→200、「五十」→50、「80」→80。
static func cn_number(s: String) -> int:
	if s.is_valid_int():
		return int(s)
	var total := 0
	var cur := -1
	var last_unit := 1
	for ch in s:
		if ch == "十":
			total += (cur if cur >= 0 else 1) * 10
			cur = -1
			last_unit = 10
		elif ch == "百":
			total += (cur if cur >= 0 else 1) * 100
			cur = -1
			last_unit = 100
		elif ch in ["零", "〇"]:
			last_unit = 10  # 「一百零五」的五是個位
			cur = -1
		elif CN_DIGIT.has(ch):
			cur = CN_DIGIT[ch]
	if cur >= 0:
		total += cur * (last_unit / 10 if last_unit > 1 else 1)
	return total


static func _normalize(text: String) -> String:
	var t := text.strip_edges()
	for i in FULLWIDTH.length():
		t = t.replace(FULLWIDTH[i], str(i))
	for w in ["然後", "接著", "再來", "之後再"]:
		t = t.replace(w, "，")
	t = t.replace("剎車", "煞車")
	t = t.replace("接", "，接")
	return t


## 依標點切段，並記下這段是不是用驚嘆號結尾。
static func _segments(t: String) -> Array:
	var segs := []
	var cur := ""
	for ch in t:
		if ch in ["，", ",", "。", ".", "、", "；", ";", "？", "?", "！", "!", "\n"]:
			if not cur.strip_edges().is_empty():
				segs.append({"s": cur.strip_edges(), "excl": ch in ["！", "!"]})
			elif ch in ["！", "!"] and not segs.is_empty():
				segs[-1]["excl"] = true
			cur = ""
		else:
			cur += ch
	if not cur.strip_edges().is_empty():
		segs.append({"s": cur.strip_edges(), "excl": false})
	return segs


## 給 HUD 看的「理解成」。
static func describe(actions: Array) -> String:
	const CMD_ZH := {"brake_hard": "急煞", "stop": "停車", "slow": "減速", "go": "加速",
		"nudge_left": "往左偏", "nudge_right": "往右偏"}
	const FIX_ZH := {"cancel": "取消上一條", "flip": "上一條左右對調", "tighter": "上一條角度加大", "looser": "上一條角度減小"}
	var parts: Array[String] = []
	for a in actions:
		match a["type"]:
			"note":
				parts.append("路書［%s］" % a["note"].describe())
			"cmd":
				parts.append("立即［%s］" % CMD_ZH[a["cmd"]])
			"fix":
				parts.append("修正［%s］" % FIX_ZH[a["fix"]])
			"chat":
				parts.append("（沒聽懂，當作閒聊）")
	return "、".join(parts)
