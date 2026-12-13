class_name NoteParser
extends RefCounted
## 規則式路書解析器：基準線，也是 Laya 模型（nlu/）的備援。兩者輸出格式相同。
##
## parse() 回傳 Array[Dictionary]，每個元素是：
##   {"type": "note", "note": PaceNote}
##   {"type": "cmd", "cmd": "brake_hard" | "stop" | "slow" | "go"}
##   {"type": "fix", "fix": "cancel" | "flip" | "tighter" | "looser" | "earlier" | "later"}
## 路書（PaceNote）的種類：corner 轉彎、lane 平移車線、pass 超車、straight 直線。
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
const ANGLE_MIN := 5  ## 方向後面的數字在這個範圍內才算角度（「右10」= 小修正）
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
	"earlier": ["早一點", "提早", "早點", "再早"],
	"later": ["晚一點", "晚點", "延後", "再晚"],
}
const PASS_WORDS := ["超車", "超過", "超他", "超越", "超前"]
## 「不要轉了」「改直走」：全部取消（正在做的也停）
const CLEAR_WORDS := ["不要轉", "別轉", "不轉了", "改直走", "直走", "全部取消", "都取消", "通通取消", "全取消"]
## 「打直」：只停掉正在轉的彎（後面的指令留著）
const STRAIGHTEN_WORDS := ["打直", "拉直", "回正", "擺正", "轉正", "別再轉", "不要再轉", "停止轉", "停轉"]
## 「改成右40」：後面的指令取代上一條
static var _re_replace := RegEx.create_from_string("^(?:不是[，,]?\\s*)?(?:改成|改為|換成|改)")
const NOW_WORDS := ["現在", "馬上", "立刻", "直接", "這裡"]
## 沒講數字的距離：「前面右轉」「等一下左轉」→ 固定的預設距離（看預測路線再用「遠一點／近一點」調）
const VAGUE_DIST := [["等一下", 100.0], ["等等", 100.0], ["待會", 100.0], ["再過去", 100.0],
	["前面", 50.0], ["前方", 50.0], ["前頭", 50.0]]
## 微調上一條（整句只有這些）：「多一點」「少一點」「遠一點後才右轉」「近一點就右轉」；「很多」= 兩倍
const NUDGE_WORDS := [
	["tighter", ["多轉一點", "轉多一點", "多一點", "多一些", "多點", "不夠"]],
	["looser", ["少轉一點", "轉少一點", "少一點", "少一些", "少點", "太多了", "太多"]],
	["later", ["遠一點", "遠一些", "遠點", "過去一點", "晚一點", "晚點"]],
	["earlier", ["近一點", "近一些", "近點", "早一點", "早點"]],
]
const NUDGE_BIG := {"tighter": "多很多", "looser": "少很多", "later": "遠很多", "earlier": "近很多"}
const NUDGE_FILLER := "左右邊轉彎就才再後的要那個啦喔欸吧呀啊阿嘛哦一下，,。.！!？? "
const STRAIGHT_WORDS := ["直線", "直的", "直路", "平的", "全油", "踩到底", "全速"]
const CMD_WORDS := [
	["stop", ["停車", "停下", "停"]],
	["brake_hard", ["煞車", "煞", "剎"]],
	["slow", ["慢", "減速", "收油"]],
	["go", ["衝", "加速", "快一點", "快點", "出發", "開車", "走吧", "繼續"]],
]
const NUDGE_HINTS := ["一點", "一下", "一些"]
const FILLERS := ["啦", "喔", "欸", "耶", "呀", "啊", "阿", "吧", "嘛", "哦", "！", "!", " "]

static var _re_dir := RegEx.create_from_string("(左|右)")
static var _re_dirangle := RegEx.create_from_string("(左|右)(?:邊|側|手)?\\s*(?:([0-9]+|[零〇一二兩两三四五六七八九十百]+)(?![0-9]*\\s*(?:公尺|米|m|之後|以後|後|點|下|些))\\s*度?)?")
static var _re_lane := RegEx.create_from_string("(?:靠|偏|移|往|換到|切到)\\s*(左|右)|(左|右)邊?(?:靠|移)")
## 沒講方向的轉彎（「轉90」「100後轉彎」）：角度 = 「轉」後面的數字或「N度」
static var _re_turn_angle := RegEx.create_from_string("(?:轉|彎)\\s*([0-9]+|[零〇一二兩两三四五六七八九十百]+)(?![0-9]*\\s*(?:公尺|米|m|之後|以後|後))\\s*度?|([0-9]+|[零〇一二兩两三四五六七八九十百]+)\\s*度")
## 回答裡的數字：單位決定是角度還是距離
static var _re_ans_num := RegEx.create_from_string("([0-9]+|[零〇一二兩两三四五六七八九十百]+)\\s*(度|公尺|米|m)?\\s*(之後|以後|後)?")
const ANSWER_FILLER := "轉彎邊側手的是在再大概約吧啦喔欸耶呀啊阿嘛哦好，,。.、！!？? ~～"
static var _re_num := RegEx.create_from_string("([0-9]+|[零〇一二兩两三四五六七八九十百]+)\\s*(公尺|米|m)?\\s*(之後|以後|後)?")


static func parse(text: String) -> Array:
	var nudges := nudge(text)
	if not nudges.is_empty():
		return nudges
	if _has_any(text, STRAIGHTEN_WORDS):
		return [{"type": "fix", "fix": "straighten"}]
	if _has_any(text, CLEAR_WORDS):
		return [{"type": "fix", "fix": "clear"}]
	var replace := false
	var rm := _re_replace.search(text.strip_edges())
	if rm != null:
		replace = true
		text = text.strip_edges().substr(rm.get_end())
	var out := _parse(text)
	if replace:
		for a in out:
			if a["type"] == "note":
				a["note"].replace = true
				break
	return out


static func _parse(text: String) -> Array:
	var out := []
	var pending_dist := -1.0
	var pending_into := false
	var now := _has_any(text, NOW_WORDS)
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
			n.dist = maxf(_find_distance(s), 0.0)
			out.append({"type": "note", "note": n})
			continue

		var dirs := _re_dir.search_all(s)
		# 超車：「從左超車」「右邊超過去」（沒講方向就從左超）
		if _has_any(s, PASS_WORDS):
			var n := PaceNote.new()
			n.kind = "pass"
			n.dir = -1 if (not dirs.is_empty() and dirs[0].get_string() == "右") else 1
			n.dist = _find_distance(s.substr(0, s.find("超")))
			out.append({"type": "note", "note": n})
			continue
		# 平移車線：「靠左」「50後靠右2公尺」「往左一點」
		var lm := _re_lane.search(s)
		if lm != null:
			var n := PaceNote.new()
			n.kind = "lane"
			n.dir = 1 if (lm.get_string(1) + lm.get_string(2)) == "左" else -1
			var before := s.substr(0, lm.get_start())
			var after := s.substr(lm.get_end())
			n.amount = _lane_amount(after)
			n.dist = _find_distance(before)
			if n.dist < 0.0 and pending_dist > 0.0:
				n.dist = pending_dist
				pending_dist = -1.0
			out.append({"type": "note", "note": n})
			continue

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
			elif _has_any(s, ["靠邊", "靠一邊", "閃邊", "閃一邊", "讓開", "讓一下"]):
				out.append({"type": "note", "note": _lane_note(0, _lane_amount(s), maxf(_find_distance(s), 0.0))})
			elif ("轉" in s or "彎" in s) and (_re_num.search(s) != null or _angle_word(s) > 0 \
					or _strip_fillers(s).length() <= 3):
				out.append({"type": "note", "note": _dirless_corner(s)})  # 車手會問左還是右
			else:
				var d := _find_distance(s)
				if d > 0.0:
					pending_dist = d  # 例如「一百後」，套到下一條路書
			continue

		# 「左左左」「右！」：只有方向字（加語助詞）→ 馬上往那邊平移一點
		if _strip_fillers(s).replace("左", "").replace("右", "").replace("邊", "").is_empty():
			if seg["excl"] or dirs.size() >= 2 or _strip_fillers(s).length() <= 2:
				out.append({"type": "note", "note": _lane_note(1 if dirs[0].get_string() == "左" else -1, PaceNote.LANE_SMALL, 0.0)})
				continue

		# 一段裡有好幾個方向（「右90左45」）→ 依方向字切開
		var subs: Array[String] = []
		for k in dirs.size():
			var a0 := 0 if k == 0 else dirs[k].get_start()
			var b0 := s.length() if k == dirs.size() - 1 else dirs[k + 1].get_start()
			subs.append(s.substr(a0, b0 - a0))
		for sub in subs:
			var r := _parse_corner(sub, seg["excl"])
			if r.has("lane"):
				out.append({"type": "note", "note": r["lane"]})
				continue
			var note: PaceNote = r["note"]
			if pending_into:
				note.after_prev = true
				note.dist = 0.0
				pending_into = false
			if note.dist < 0.0 and pending_dist > 0.0:
				note.dist = pending_dist
				pending_dist = -1.0
			# 寫在方向後面的距離（「右90 80 左45」）是到下一條的距離
			if r.has("trailing_dist"):
				pending_dist = r["trailing_dist"]
			out.append({"type": "note", "note": note})
	# 句尾剩下的距離（「左45 一百後」）給最後一條沒有距離的路書
	if pending_dist > 0.0:
		for k in range(out.size() - 1, -1, -1):
			if out[k]["type"] == "note" and out[k]["note"].kind == "corner":
				if out[k]["note"].dist < 0.0:
					out[k]["note"].dist = pending_dist
				break
	# 同一句話裡第二條以後：距離從上一條做完的地方算；沒講距離就是緊接著
	var first := true
	for a in out:
		if a["type"] != "note" or a["note"].kind == "straight":
			continue
		var n: PaceNote = a["note"]
		n.text = text
		if first:
			first = false
			if n.dist < 0.0 and (now or n.kind != "corner"):
				n.dist = 0.0  # 「現在右90」；平移、超車沒講距離 = 馬上
			elif n.dist < 0.0:
				n.dist = vague_dist(text)  # 「前面右轉」
		else:
			n.after_prev = true
			if n.dist < 0.0:
				n.dist = 0.0
	if out.is_empty():
		out.append({"type": "chat"})
	return out


## 車手剛問了 slot（dir／dist）時的規則解析：簡短回答 → [{"type": "answer", ...}]，不然照一般解析。
## note = 車手手上那條；評測時沒有就用一條空白轉彎。
static func parse_with_question(text: String, slot: String, note: PaceNote = null) -> Array:
	if slot.is_empty():
		return parse(text)
	if note == null:
		note = PaceNote.new()
		note.dir = 0 if slot == "dir" else 1
		note.angle_given = false
		note.dist = -1.0
	var ans := parse_answer(text, note, slot)
	if ans.is_empty():
		return parse(text)
	ans["type"] = "answer"
	return [ans]


## 整句只有微調詞 → [{fix}...]（「很多」放兩次）；不是就回傳 []。
static func nudge(text: String) -> Array:
	var rest := text.strip_edges()
	var out := []
	for kv in NUDGE_WORDS:
		var big: String = NUDGE_BIG[kv[0]]
		var n := 0
		if big in rest:
			rest = rest.replace(big, " ")
			n = 2
		for w in kv[1]:
			if w in rest:
				rest = rest.replace(w, " ")
				n = maxi(n, 1)
		for i in n:
			out.append({"type": "fix", "fix": kv[0]})
	for ch in NUDGE_FILLER:
		rest = rest.replace(ch, "")
	return out if rest.is_empty() else []


static func vague_dist(text: String) -> float:
	for kv in VAGUE_DIST:
		if kv[0] in text:
			return kv[1]
	return -1.0


static func _dirless_corner(s: String) -> PaceNote:
	var n := PaceNote.new()
	n.dir = 0
	var rest := s
	var m := _re_turn_angle.search(s)
	var ang := -1
	if m != null:
		ang = cn_number(m.get_string(1) + m.get_string(2))
		rest = s.substr(0, m.get_start()) + " " + s.substr(m.get_end())
	if ang < ANGLE_MIN or ang > ANGLE_MAX:
		ang = _angle_word(s)
	if ang > 0:
		n.angle = ang
	else:
		n.angle = 90
		n.angle_given = false
	n.dist = _find_distance(rest)
	return n


## 回答車手的問題（「多遠？」→「100」「現在」；「左還是右？」→「右」；「幾度？」→「45」）。
## note = 車手手上那條沒講完整的路書，slot = 正在問的（dir/angle/dist）。
## 回傳 {dir?, angle?, dist?}；看起來不是回答（是別的指令）就回傳 {}。
static func parse_answer(text: String, note: PaceNote, slot: String) -> Dictionary:
	var t := text.strip_edges()
	for i in FULLWIDTH.length():
		t = t.replace(FULLWIDTH[i], str(i))
	t = t.replace("左右", "")  # 「100左右」= 大概 100
	if t.is_empty() or not nudge(t).is_empty() or _match_cmd(t) != "" or _match_any(t, FIX_WORDS) != "" or _has_any(t, CLEAR_WORDS) \
			or _has_any(t, STRAIGHTEN_WORDS):
		return {}
	var corner := note.kind == "corner"
	if corner and (_re_lane.search(t) != null or _has_any(t, PASS_WORDS)):
		return {}
	if not corner and ("轉" in t or "彎" in t or "度" in t):
		return {}
	var ans := {}
	var rest := t
	for w in NOW_WORDS:
		if w in rest:
			ans["dist"] = 0.0
			rest = rest.replace(w, " ")
	for kv in VAGUE_DIST:
		if kv[0] in rest:
			if not ans.has("dist"):
				ans["dist"] = kv[1]
			rest = rest.replace(kv[0], " ")
	if corner:
		for pair in ANGLE_WORDS:
			if pair[0] in rest:
				ans["angle"] = pair[1]
				rest = rest.replace(pair[0], " ")
				break
	var bare := []  # [值, 是否緊接在方向後面]
	for m in _re_ans_num.search_all(rest):
		var v := cn_number(m.get_string(1))
		if v <= 0:
			if v == 0 and m.get_string(2) != "度":
				ans["dist"] = 0.0  # 「0」= 現在
			continue
		if m.get_string(2) == "度":
			ans["angle"] = v
		elif not m.get_string(2).is_empty() or not m.get_string(3).is_empty():
			ans["dist"] = float(v)
		else:
			var before := rest.substr(0, m.get_start()).strip_edges().trim_suffix("轉").trim_suffix("邊").strip_edges()
			bare.append([v, before.ends_with("左") or before.ends_with("右")])
	rest = _re_ans_num.sub(rest, " ", true)
	var has_l := "左" in rest
	var has_r := "右" in rest
	if has_l and has_r:
		return {}
	if has_l or has_r:
		ans["dir"] = 1 if has_l else -1
	for ch in "左右" + ANSWER_FILLER:
		rest = rest.replace(ch, "")
	if not rest.is_empty():
		return {}  # 還有別的字：不是單純的回答
	# 沒有單位的數字：方向後面的是角度；其他先給正在問的，再給其他還缺的
	for b in bare:
		var v: int = b[0]
		var slots := []
		if b[1] and corner:
			slots.append("angle")
		if slot in ["angle", "dist"]:
			slots.append(slot)
		if corner and not note.angle_given:
			slots.append("angle")
		if note.dist < 0.0:
			slots.append("dist")
		for sl in slots:
			if ans.has(sl):
				continue
			if sl == "angle" and (v < ANGLE_MIN or v > ANGLE_MAX):
				continue
			ans[sl] = v if sl == "angle" else float(v)
			break
	# 跟已經講過的不一樣（「左轉幾度？」→「右轉」「150後右90」）= 新的指令，不是回答
	if ans.has("dir") and note.dir != 0 and ans["dir"] != note.dir:
		return {}
	if ans.has("angle") and corner and note.angle_given and ans["angle"] != note.angle:
		return {}
	if ans.has("dist") and note.dist >= 0.0 and not note.after_prev and ans["dist"] != note.dist:
		return {}
	return ans


static func _lane_note(dir: int, amount: float, dist: float) -> PaceNote:
	var n := PaceNote.new()
	n.kind = "lane"
	n.dir = dir
	n.amount = amount
	n.dist = dist
	return n


## 平移幾公尺：「3公尺」「兩米」「3」（≤ 10）、「一點」= 1.5、「多一點」= 5，沒講 = 3。
static func _lane_amount(s: String) -> float:
	if _has_any(s, ["多一點", "很多", "大一點"]):
		return 5.0
	if _has_any(s, NUDGE_HINTS):
		return PaceNote.LANE_SMALL
	var m := _re_num.search(s)
	if m != null:
		var v := cn_number(m.get_string(1))
		if v > 0 and v <= 10 and m.get_string(3).is_empty():
			return float(v)
	return PaceNote.LANE_DEFAULT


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
	# 沒有角度、有「一點／一下」→ 馬上平移一點，不是轉彎
	var rest_nv := rest
	for kv in VAGUE_DIST:
		rest_nv = rest_nv.replace(kv[0], " ")  # 「等一下左轉」的「一下」不是「一點」
	if ang < 0 and _has_any(rest_nv, NUDGE_HINTS) and _find_distance(rest) < 0.0:
		return {"lane": _lane_note(dir, PaceNote.LANE_SMALL, 0.0)}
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
	const FIX_ZH := {"straighten": "打直（停掉正在轉的彎）", "clear": "全部取消、直直開", "cancel": "取消上一條", "flip": "上一條左右對調", "tighter": "上一條角度加大", "looser": "上一條角度減小",
		"earlier": "上一條提早 15 m", "later": "上一條延後 15 m"}
	var parts: Array[String] = []
	for a in actions:
		match a["type"]:
			"note":
				parts.append("路書［%s］" % a["note"].describe())
			"cmd":
				parts.append("立即［%s］" % CMD_ZH[a["cmd"]])
			"fix":
				var fz: String = FIX_ZH[a["fix"]]
				var t := int(a.get("target", 1))
				if t != 1:  # Laya 看了之前的指令，挑了比較早講的那條
					fz = fz.replace("上一條", "倒數第 %d 條" % t) if fz.contains("上一條") else "倒數第 %d 條：%s" % [t, fz]
				parts.append("修正［%s］" % fz)
			"chat":
				parts.append("（沒聽懂，當作閒聊）")
			"ask":
				parts.append("（車手回問：%s）" % a.get("say", ""))
			"answer":
				var p := []
				if a.has("dir"):
					p.append("左" if a["dir"] > 0 else "右")
				if a.has("dist"):
					p.append("馬上" if a["dist"] == 0.0 else "%d m 後" % roundi(a["dist"]))
				parts.append("回答［%s］" % "、".join(p))
	return "、".join(parts)
