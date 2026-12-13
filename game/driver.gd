class_name Driver
extends RefCounted
## 車手 = 照領航員的指令開車的手。車手不看路、也不會自己回到路中間：
##   沒有指令 → 照目前車頭方向一直直開（全速），路彎了就衝出去
##   「100後右90」→ 再開 100 m，開始往右轉 90 度（半徑依角度，見 PaceNote.radius()），轉完再直開
##   「向左」（沒講角度）→ 像打方向盤：馬上往左打，轉 OPEN_MAX（90）度就自己停（半徑 OPEN_RADIUS）；
##     玩家用一般的話調整：「彎加大／轉更多／少一點」= ±FIX_ANGLE 度、「早一點／晚一點」；不用說「好」
##     （說了也可以：轉到一半說「好／回正」就停在那裡）。「100後向左」一樣，只是 100 m 後才打
##   「向左一點點」→ 車頭往左擺一點（10 度）就停，照新方向直開
##   「現在…」的轉彎（和沒講角度、開始轉了的）= 打方向盤：只管車頭方向，不追算好的線——
##     每一幀從車子現在的位置重算，轉到車頭到目標方向為止；所以不會為了回到線上又往反方向打
##   轉完（或說「好」）車子還在轉的慣性：先把轉動停下來，車頭停在哪就往哪直開
##   「靠左」「50後靠右2公尺」→ 平移車線
##   「從左超車」→ 往左平移 4 m，超過前車後再平移回來
## 車手唯一自己會做的事：前面有車擋在路線上就跟在後面（不會自己追撞）。
## 撞牆 → 愣一下，車子被放回路中間，路書清空。
##
## 計畫路線（plan）：從錨點（anchor）開始，照指令一步一步算出來的折線。車子用 pure pursuit 追這條線，
## 速度依路線曲率決定。畫面上的預定路線 = 照這個計畫跑物理模擬的結果。

const PS := 1.0  ## 計畫路線取樣間隔（公尺）
const PLAN_LEN := 600.0
const FOLLOW_GAP := 7.0  ## 跟車距離（車尾到車頭）
const CAR_LEN := 4.2
const LANE_ACCEL := 8.0  ## 平移車線時的側向加速度上限（決定平移要多長）
const CRASH_PAUSE := 1.5
const FIX_SHIFT := 15.0  ## 「遠一點／近一點」一次移多少公尺
const FIX_ANGLE := 20  ## 「多一點／少一點」一次加減幾度（15 使用者覺得幾乎沒動）

# ---- 可調參數 ----
const NOW_DIST := 5.0  ## 距離這麼近（「現在」「1」）就算立刻
const OPEN_MAX := 90  ## 轉彎沒講角度：轉這麼多就停（使用者 12/14：不要「一直轉、說好才停」，用「彎加大」之類的話調整）
static var OPEN_RADIUS := 15.0  ## 沒講角度時打方向盤的半徑（公尺）：賽道上 60–90 度的彎轉得過去（車手會先煞到轉得過的速度）
const R_STEER_MIN := 8.0  ## 打方向盤最急的半徑
static var STEER_LAT := 0.5  ## 邊轉邊煞：快的時候先用幾成抓地力轉（剩下的給煞車），慢下來再轉急（摩擦圓）
const STEER_EARLY := 10.0  ## 「50後向左」：轉彎點前幾公尺就要煞到轉得過的速度
const STEER_DECEL := 4.0  ## 「50後向左」：講了之後慢慢煞（m/s²），不是先加速再急煞
const STEER_DONE := 2.0  ## 打方向盤：還差幾度以內就算轉到了（不然最後幾度會拖很久）
const STUCK_TIME := 1.0  ## 貼著牆停住幾秒算卡住
var _stuck_t := 0.0
const RECENT_STEER := 4.0  ## 打方向盤轉完幾秒內說「更多／少一點」，還算是在說剛剛那個
var _last_steer := {}  ## 最近轉完的打方向盤 {dir, t}
static var STEER_BRAKE := 0.6  ## 打方向盤時煞車最多踩幾成（留抓地力給轉向）
const STEER_BRAKE_HARD := 0.45  ## 轉彎中玩家喊「煞車」：煞車前輪分六成，踩到 0.6 前輪只剩一半抓地力，幾乎轉不動
                               ## （重播「煞車後往左轉」：0.6 → 1 秒轉 5 度，0.45 → 12 度；1.0 = 完全不轉）
const TEMP_HOLD := 50.0  ## 「暫時靠左」：移過去之後開這麼遠再回來
const SETTLE_RATE := 0.06  ## 收方向盤：車子轉動（rad/s）小於這個才算穩，之後照車頭方向直開
var a_lat_plan := 13.5  ## 轉彎速度 = sqrt(a_lat × 半徑)（前輪抓地約 16.8）
var a_brake_plan := 11.0
var v_top := 80.0

var track: Track
var car: CarSim
var others: Array = []  ## 其他車（CarSim），由 RaceWorld 設定
var started := false
var predicting := false

## 指令：{note, kind, s0, len, dir, radius, shift, pass_car, returned}
var maneuvers: Array[Dictionary] = []
var s_car := 0.0  ## 車子在計畫路線上的里程
var _anchor_pos := Vector2.ZERO
var _anchor_yaw := 0.0
var _anchor_s := 0.0
var path_pts := PackedVector2Array()
var path_k := PackedFloat32Array()  ## 左轉為正
var path_vcap := PackedFloat32Array()
var _pi := 0
var _dirty := true
var _seq := 0  ## 指令講出來（或被修正）的順序：「多一點」「不要右轉了」從最近的找
## 車手在等回答（指令講不完整）：{actions: 還沒做的, prev_end, slot: dir/angle/dist, s_said, t_ms}
var question: Dictionary = {}

var _override := ""
var _override_until := -INF
var _stopped := false
var _crash_until := -INF
var _bumps_seen := 0
var _settle := false  ## 收方向盤中（見 _settle_step）
var _last_lane := {}  ## 最近做完、沒有回來的平移 {dir, amount}：「回來」用

var speech := ""
var speech_time := -INF
var events: Array = []
var stats := {"crash": 0, "notes": 0, "no_dist": 0, "car_hit": 0}
var dbg := {}


func _init(c: CarSim) -> void:
	car = c
	track = c.track
	reset()


func reset() -> void:
	maneuvers.clear()
	started = false
	_stopped = false
	_override = ""
	_crash_until = -INF
	_bumps_seen = car.bumps
	_seq = 0
	_settle = false
	_last_lane = {}
	_last_steer = {}
	question = {}
	_rebase_at_car()


# ---------------- 指令 ----------------

func apply(actions: Array) -> void:
	if not question.is_empty():
		if actions.size() == 1 and actions[0]["type"] == "fix" and actions[0]["fix"] == "cancel":
			question = {}
			_say("好，算了")
			return
		for a in actions:  # 講了新的指令 → 不等那個回答了
			if a["type"] == "note" or (a["type"] == "fix" and a["fix"] == "clear"):
				question = {}
				break
	_run(actions, -1.0)


func _run(actions: Array, prev_end: float) -> void:
	for i in actions.size():
		var a: Dictionary = actions[i]
		match a["type"]:
			"note":
				var note: PaceNote = a["note"]
				if note.replace:
					_take_over(note)
				if note.kind == "corner" and not note.angle_given:
					note.angle = OPEN_MAX  # 沒講角度 = 90 度，轉完自己停
					if note.dist < 0.0 and not note.after_prev:
						note.dist = 0.0  # 「向左」沒講什麼時候 = 現在
				var slot := missing(note)
				if slot != "":
					# 講不完整：這條和同一句後面的先留著，問清楚再做
					question = {"actions": actions.slice(i), "prev_end": prev_end, "slot": slot,
						"s_said": s_car, "t_ms": Time.get_ticks_msec()}
					if slot == "dist":
						stats["no_dist"] += 1
					stats["asked"] = int(stats.get("asked", 0)) + 1
					_say(_question_text(note, slot))
					_log("ask", {"slot": slot, "note": note.to_dict()})
					return
				prev_end = _add_note(note, prev_end)
			"cmd":
				_command(a["cmd"])
			"fix":
				_fix(a["fix"], int(a.get("target", 1)))
			"chat":
				_say("蛤？")
			"ask":
				_say(str(a.get("say", "蛤？")))
			"answer":
				if asking():
					answer(a)
					return  # 回答之後的東西由 answer() 接著做
				_say("蛤？我又沒問")


## 還缺什麼：「dir」左右、「angle」角度（轉彎）、「dist」距離；都有了回傳 ""。
static func missing(note: PaceNote) -> String:
	if note.kind in ["corner", "lane", "pass"] and note.dir == 0:
		return "dir"
	if note.kind != "straight" and note.dist < 0.0:
		return "dist"
	return ""


func _question_text(note: PaceNote, slot: String) -> String:
	var side := "左" if note.dir > 0 else "右"
	match slot:
		"dir":
			return "左還是右？"
		"angle":
			return "%s轉幾度？" % side
	return "%s，什麼時候轉？" % note.describe(false)


func asking() -> bool:
	return not question.is_empty()


func question_note() -> PaceNote:
	return question["actions"][0]["note"] if asking() else null


## 回答車手的問題：ans 可能有 dir、angle、dist。補好之後接著做；還缺就再問。
func answer(ans: Dictionary) -> void:
	var q := question
	question = {}
	var note: PaceNote = q["actions"][0]["note"]
	if ans.has("dir"):
		note.dir = int(ans["dir"])
	if ans.has("angle"):
		note.angle = int(ans["angle"])
		note.angle_given = true
	if ans.has("dist"):
		note.dist = float(ans["dist"])  # 從回答的這一刻算
		note.after_prev = false
	elif note.dist > 0.0 and not note.after_prev:
		note.dist = maxf(note.dist - (s_car - q["s_said"]), 0.0)  # 原本講的距離從講的那一刻算
	_run(q["actions"], q["prev_end"])


func drop_question(say := "算了，當我沒問") -> void:
	if asking():
		question = {}
		_say(say)


## 加一條指令；回傳它做完時的里程（同一句話的下一條從這裡量）。
func _add_note(note: PaceNote, prev_end: float) -> float:
	var now := not note.after_prev and note.dist >= 0.0 and note.dist <= NOW_DIST
	if note.kind == "straight":
		if now and _turning():
			_straighten()
		else:
			_say("直走，收到")
		return prev_end
	# 轉彎中下「現在左10」：正在轉的彎停掉，從車子現在的方向照新的轉（轉過頭可以拉回來）
	var cut := note.kind == "corner" and now and _turning()
	if cut:
		_stop_current()
	started = true
	_stopped = false
	var base := s_car if (not note.after_prev or prev_end < 0.0) else prev_end
	var m := {"note": note, "kind": note.kind, "dir": note.dir, "s0": base + note.dist,
		"returned": false, "pass_car": -1, "open": note.kind == "corner" and not note.angle_given,
		"steer": note.kind == "corner" and not note.exact and (now or not note.angle_given),
		"v_said": car.speed}  # 講的時候的速度：之後到轉彎前不會比這快
	_shape(m)
	_seq += 1
	m["seq"] = _seq
	maneuvers.append(m)
	_sort()
	_dirty = true
	stats["notes"] += 1
	_log("note", {"said": note.to_dict(), "in": roundi(m["s0"] - s_car)})
	if cut:
		_say("停，改" + note.describe(false) + "！")
	elif note.dist == 0.0 and not note.after_prev:
		_say(note.describe(false) + "！")
	else:
		_say("%s，收到" % note.describe())
	note.replace = false  # 取代完了：清單上不用再寫「改成」
	return m["s0"] + m["len"]


## 還沒做完的指令，照講出來的順序（舊 → 新）。
func recent() -> Array[Dictionary]:
	var r: Array[Dictionary] = maneuvers.filter(func(m): return not m.get("returning", false))  # 超車後自動回來的不算
	r.sort_custom(func(x, y): return x.get("seq", 0) < y.get("seq", 0))
	return r


## 清單裡第 t 近講的那條（1 = 最近）；沒有就回傳 {}。
func _target(t: int) -> Dictionary:
	var r := recent()
	if t < 1 or t > r.size():
		return {}
	return r[r.size() - t]


## 給 Laya 看的「之前的指令」：最近 3 條（舊 → 新），每條加上離車子還有幾公尺（<= 0 = 正在做）。
func history_for_nlu() -> Array:
	var out := []
	for m in recent().slice(-3):
		var d: Dictionary = (m["note"] as PaceNote).to_dict()
		d["dir"] = m["dir"]
		d["in"] = roundi(m["s0"] - s_car)
		out.append(d)
	return out


## 「改成右40」「把左45改成右45」：取代清單裡第 note.target 條。那條還沒開始 → 沒講距離就沿用它的開始點；
## 已經在做了 → 停掉，從現在開始。沒有可以改的就當成新的一條。
func _take_over(note: PaceNote) -> void:
	var old := _target(note.target)
	if old.is_empty():
		return
	var old_s0: float = old["s0"]
	maneuvers.erase(old)
	note.after_prev = false
	if old_s0 <= s_car:
		_stop_current()
		if note.dist < 0.0:
			note.dist = 0.0
	elif note.dist < 0.0:
		note.dist = old_s0 - s_car
	_dirty = true


## 正在做的指令全部停掉（已經轉的角度保留），從車子現在的位置和方向重新算路線。
## 車子正在某個轉彎指令裡。
func _turning() -> bool:
	for m in maneuvers:
		if m["kind"] == "corner" and m["s0"] <= s_car and s_car < m["s0"] + m["len"]:
			return true
	return false


## 「打直」「好」：正在轉的彎停掉，先收方向盤，車頭停在哪就往哪直開；還沒開始的指令留著。
func _straighten() -> void:
	if not _turning():
		_say("現在沒在轉啊")
		return
	_stop_current()
	_settle = true
	_say("好，打直")


## 打方向盤、正在轉（或馬上要轉）：速度壓到要的半徑轉得過去（像真的駕駛：打下去同時煞車）。
## 還沒到的（「50後向左」）先煞：到轉彎點前 STEER_EARLY 公尺就要到這個速度，到了才不會因為太快而轉得很大（看起來像晚轉）。
func _steer_speed() -> float:
	var v := INF
	for m in maneuvers:
		if not m.get("steer", false) or s_car >= m["s0"] + m["len"] + 1.0 or not m.has("r_base"):
			continue
		var vt := sqrt(a_lat_plan * float(m["r_base"]))
		var d: float = m["s0"] - s_car
		if d <= NOW_DIST:
			v = minf(v, vt)
		else:
			# 講了「100後向左」就不再加速（像人一樣鬆油門），用 STEER_DECEL 慢慢煞到轉得過的速度
			var vb := sqrt(vt * vt + 2.0 * STEER_DECEL * maxf(d - STEER_EARLY, 0.0))
			v = minf(v, maxf(minf(vb, m.get("v_said", vb)), vt))
	return v


## 正在打方向盤（煞車要留抓地力給轉向）
func _steering_now() -> bool:
	for m in maneuvers:
		if m.get("steer", false) and m["s0"] <= s_car + NOW_DIST and s_car < m["s0"] + m["len"] + 1.0:
			return true
	return false


## 打方向盤式的轉彎（m.steer）開始後：每一幀錨點放回車子上，只轉剩下的角度（目標 = 開始時的車頭 ± 角度）。
## 不追之前算好的線，所以車子落後了也不會為了追線多轉、再往反方向拉回來。
## 剩下的角度小到車子靠慣性就會轉完 → 結束，收方向盤（_settle）。
func _steer_step() -> void:
	for m in maneuvers:
		if not m.get("steer", false) or m["s0"] > s_car:
			continue
		var note: PaceNote = m["note"]
		if not m.has("yaw_goal"):
			m["yaw_goal"] = car.yaw + m["dir"] * deg_to_rad(note.angle)
		var left: float = wrapf(float(m["yaw_goal"]) - car.yaw, -PI, PI) * m["dir"]  # 還要轉多少（rad）
		var coast: float = absf(car.yaw_rate) * 0.25  # 收方向盤時靠慣性還會再轉的量
		if left <= maxf(coast, deg_to_rad(STEER_DONE)):
			_last_steer = {"dir": m["dir"], "t": car.time}
			maneuvers.erase(m)
			_rebase_at_car()
			_settle = true
			_dirty = true
			return
		_rebase_at_car()
		m["s0"] = s_car
		_shape(m)
		m["len"] = (left - coast) * m["radius"]
		return


func _stop_current() -> void:
	for m in maneuvers.duplicate():
		if m["s0"] <= s_car:
			maneuvers.erase(m)
	_rebase_at_car()


func _sort() -> void:
	maneuvers.sort_custom(func(x, y): return x["s0"] < y["s0"])


## 依路書算出動作的長度、半徑、平移量。
func _shape(m: Dictionary) -> void:
	var note: PaceNote = m["note"]
	match m["kind"]:
		"corner":
			if m.get("open", false):
				m["r_base"] = maxf(OPEN_RADIUS * note.manner_scale(), R_STEER_MIN)
			else:
				m["r_base"] = note.radius()
			m["radius"] = m["r_base"]
			if m.get("steer", false) and m["s0"] <= s_car + NOW_DIST:
				# 打方向盤、現在就打：車速快時一下子轉不了那麼急（會甩），先用抓得住的半徑，
				# 同時煞車（_steer_speed）；慢下來半徑就跟著縮到要的 r_base
				# 還在煞（比目標速度快）時只用 STEER_LAT 成抓地力轉，慢到目標速度就全部拿來轉
				var v_t := sqrt(a_lat_plan * float(m["r_base"]))
				var frac := lerpf(1.0, STEER_LAT, clampf((car.speed - v_t) / (0.3 * v_t), 0.0, 1.0))
				m["radius"] = maxf(m["r_base"], car.speed * car.speed / (a_lat_plan * frac))
			m["len"] = deg_to_rad(note.angle) * m["radius"]
		"lane", "pass":
			var amt: float = m.get("amt", note.amount if m["kind"] == "lane" else PaceNote.PASS_SHIFT)
			m["shift"] = amt * m["dir"]
			m["len"] = _lane_len(amt) * (note.manner_scale() if m["kind"] == "lane" else 1.0)
			if m["kind"] == "pass" and m["pass_car"] < 0:
				m["pass_car"] = _car_ahead()


## 平移 amt 公尺需要的距離：側向加速度不超過 LANE_ACCEL（smoothstep 的最大側向加速度 = 6·amt·v²/L²）。
func _lane_len(amt: float) -> float:
	var v := maxf(car.speed, 15.0)
	return clampf(v * sqrt(6.0 * absf(amt) / LANE_ACCEL), 12.0, 90.0)


## 前方最近的車（超車對象）。
func _car_ahead() -> int:
	var best := -1
	var best_d := 150.0
	for k in others.size():
		var o: CarSim = others[k]
		var rel := o.pos - car.pos
		var d := rel.dot(car.forward())
		if d > 0.0 and d < best_d and absf(rel.dot(car.left())) < 8.0:
			best_d = d
			best = k
	return best


func _command(cmd: String) -> void:
	var t := car.time
	match cmd:
		"brake_hard":
			_override = "brake_hard"
			_override_until = t + 0.8
			_say("煞！")
		"slow":
			_override = "slow"
			_override_until = t + 3.0
			_say("慢一點，收到")
		"go":
			started = true
			_stopped = false
			_override = ""
			_say("出發！")
		"stop":
			_stopped = true
			_say("停車")


func _fix(fix: String, target := 1) -> void:
	if fix == "straighten":
		_straighten()
		return
	if fix == "back":
		_back()
		return
	if fix == "clear":  # 「不要轉了」「改直走」：全部取消，正在做的也停，直直開
		maneuvers.clear()
		_rebase_at_car()
		_say("好，全部取消，直直開")
		return
	if fix == "cancel" and target == 0:  # 「不需要向左一點」而清單裡沒有那條：本來就不會做
		_say("好，不做")
		return
	var m := _target(target)
	if m.is_empty() and fix in ["tighter", "looser"] and target == 1 and car.time - float(_last_steer.get("t", -INF)) < RECENT_STEER:
		# 「向右轉一點」轉完了才說「更多」：再往同一邊轉 20 度（「少一點」= 往回 20 度）
		var n := PaceNote.new()
		n.kind = "corner"
		n.dir = int(_last_steer["dir"]) * (1 if fix == "tighter" else -1)
		n.angle = FIX_ANGLE
		n.dist = 0.0
		_add_note(n, -1.0)
		_say(("多一點，" if fix == "tighter" else "少一點，") + n.describe(false))
		return
	if m.is_empty():
		_say("要改哪一個？")
		return
	var note: PaceNote = m["note"]
	var which := "" if target == 1 else note.describe(false) + " 那條，"
	if m["s0"] <= s_car and fix in ["flip", "earlier", "later"]:
		_say("來不及了，已經在做了！")
		return
	match fix:
		"clear":
			pass  # 上面已處理
		"cancel":
			maneuvers.erase(m)
			_say("好，%s不算" % (note.describe(false) + " " if target != 1 else "那條"))
		"flip":
			note.dir = -note.dir
			m["dir"] = note.dir
			_say(which + "喔，是" + ("左" if note.dir > 0 else "右") + "邊")
		"tighter", "looser":
			var step := 1 if fix == "tighter" else -1
			if m.has("yaw_goal"):  # 打方向盤式、已經在轉：目標方向多／少 20 度
				m["yaw_goal"] = float(m["yaw_goal"]) + m["dir"] * deg_to_rad(step * FIX_ANGLE)
			if m["kind"] == "corner":
				note.angle = clampi(note.angle + step * FIX_ANGLE, 5, 180)
				note.angle_given = true
			elif m["kind"] == "lane":
				note.amount = maxf(note.amount + step, 0.5)
			_say(which + ("多一點，" if step > 0 else "少一點，") + note.describe(false))
		"earlier", "later":
			var d := -FIX_SHIFT if fix == "earlier" else FIX_SHIFT
			m["s0"] = maxf(m["s0"] + d, s_car + 1.0)
			_say(which + ("近一點，%s" if d < 0 else "遠一點，%s") % note.describe(false))
	if m in maneuvers:
		_seq += 1
		m["seq"] = _seq  # 改過的那條變成「最近的」：接著說「再多一點」就是它
		_shape(m)
		_sort()
	_dirty = true


# ---------------- 計畫路線 ----------------

## 從錨點照指令算出路線。基準線照轉彎指令轉；平移車線加在基準線的左側（smoothstep）。
func _build_path() -> void:
	var n := int(PLAN_LEN / PS)
	path_pts.resize(n)
	path_k.resize(n)
	path_vcap.resize(n)
	var caution := PackedFloat32Array()
	caution.resize(n)
	var b := _anchor_pos
	var psi := _anchor_yaw
	for i in n:
		var s := _anchor_s + i * PS
		var y := 0.0
		var fac := 1.0
		var dpsi := 0.0
		for m in maneuvers:
			var s0: float = m["s0"]
			var ln: float = m["len"]
			if m["kind"] == "corner":
				if s >= s0 and s < s0 + ln:
					dpsi += m["dir"] * minf(PS, s0 + ln - s) / m["radius"]
					if m["note"].has_mod("caution"):
						fac = 0.9
			else:
				var uc := clampf((s - s0) / ln, 0.0, 1.0)
				y += m["shift"] * uc * uc * (3.0 - 2.0 * uc)
		path_pts[i] = b + Vector2(-cos(psi), sin(psi)) * y
		caution[i] = fac
		# 往前走一步：基準線依轉彎指令改方向
		psi += dpsi * 0.5
		b += Vector2(-sin(psi), -cos(psi)) * PS
		psi += dpsi * 0.5
	for i in n:
		var a := path_pts[maxi(i - 1, 0)]
		var c := path_pts[mini(i + 1, n - 1)]
		var p := path_pts[i]
		var l := maxf((c - a).length() * 0.5, 0.01)
		var k := -wrapf((c - p).angle() - (p - a).angle(), -PI, PI) / l  # 左轉為正
		if i == 0 or i == n - 1:
			k = 0.0
		path_k[i] = k
		path_vcap[i] = (sqrt(a_lat_plan / absf(k)) if absf(k) > 1e-4 else v_top) * caution[i]
	_dirty = false
	_pi = clampi(_pi, 0, n - 1)


## 錨點移到車子現在的位置（車頭方向）。
func _rebase_at_car() -> void:
	_anchor_pos = car.pos
	_anchor_yaw = car.yaw
	_anchor_s = s_car
	_pi = 0
	_dirty = true


## 收方向盤：還在轉（慣性）就把錨點一直放在車子上、方向 = 車頭，轉向只負責把轉動停下來；
## 穩了就照車頭方向直開。這樣不會為了回到原本算好的線又往反方向打。
func _settle_step() -> void:
	for m in maneuvers:
		if s_car >= m["s0"] - 2.0 and s_car < m["s0"] + m["len"]:
			_settle = false  # 下一條已經開始了
			return
	_rebase_at_car()
	if absf(car.yaw_rate) < SETTLE_RATE:
		_settle = false


## 車子不在任何指令裡時，把錨點移到路線上目前的點，做完的指令丟掉。
func _maybe_rebase() -> void:
	var done: Array = []
	for m in maneuvers:
		var e: float = m["s0"] + m["len"]
		if s_car >= m["s0"] - 2.0 and s_car < e + 2.0:
			return  # 正在做
		if e < s_car - 2.0 and not _waits_return(m):
			done.append(m)
	for m in done:
		if m["kind"] == "lane" and not m.get("returning", false) and not m["note"].temp and not m["returned"]:
			_last_lane = {"dir": m["dir"], "amount": m["note"].amount}  # 「回來」用
		if m["kind"] == "corner" and not m["note"].exact and (m.get("open", false) or m["note"].angle <= 15):
			_settle = true  # 打方向盤式的轉彎做完：收方向盤，不拉回算好的線
	if done.is_empty() and _pi < int(PLAN_LEN * 0.4 / PS):
		return
	# 新錨點 = 路線上目前的點、路線方向；做完的平移已經包含在這個點裡
	var i := _pi
	var p := path_pts[i]
	var d := path_pts[mini(i + 1, path_pts.size() - 1)] - p
	_anchor_pos = p
	_anchor_yaw = atan2(-d.x, -d.y)
	_anchor_s += i * PS
	for m in done:
		maneuvers.erase(m)
	# 平移量是相對錨點的累計：做完的已經算進新錨點，留著的（超車還沒回來）不要再算一次
	for m in maneuvers:
		if m["kind"] != "corner" and m["s0"] + m["len"] < s_car:
			m["shift"] = 0.0
	_pi = 0
	_dirty = true


func _project() -> void:
	var best := INF
	var bi := _pi
	for j in range(maxi(_pi - 5, 0), mini(_pi + 40, path_pts.size())):
		var d := path_pts[j].distance_squared_to(car.pos)
		if d < best:
			best = d
			bi = j
	_pi = bi
	# 要帶小數：打方向盤時每幀都在車子上重設錨點，車子一幀走不到半公尺（< 108 km/h），
	# 只用整數格的話 s_car 永遠不會前進，排在後面的「40後向左」就一直在 40 m 外
	var frac := 0.0
	if (_settle or _steering_now()) and bi + 1 < path_pts.size():  # 其他時候錨點不會每幀重設，照舊用整數格
		var seg := path_pts[bi + 1] - path_pts[bi]
		if seg.length_squared() > 1e-6:
			frac = clampf((car.pos - path_pts[bi]).dot(seg.normalized()), -0.5 * PS, 0.5 * PS)
	s_car = _anchor_s + _pi * PS + frac


# ---------------- 每一幀 ----------------

func step(dt: float) -> void:
	if _dirty:
		_build_path()
	_project()
	_update_pass()
	_maybe_rebase()
	_steer_step()
	if _settle:
		_settle_step()
	if _dirty:
		_build_path()
		_project()
	_check_crash()

	var t := car.time
	var v_target := minf(_plan_speed(), _steer_speed())
	if t < _override_until and _override == "slow":
		v_target *= 0.7
	if _settle:
		v_target = minf(v_target, car.speed)  # 收方向盤時先不加油（後驅，彎中催油會甩尾）
	if not started or _stopped:
		v_target = 0.0
	var err := v_target - car.speed
	var throttle := clampf(err * 0.6, 0.0, 1.0)
	var a_lat := absf(car.yaw_rate * car.speed)
	throttle *= clampf(1.0 - pow(a_lat / a_lat_plan, 2.0), 0.15, 1.0)
	var brake := clampf(-err * 0.35, 0.0, 1.0)
	if _steer_speed() < INF:
		# 邊轉邊煞：輪胎的抓地力要分給轉向，煞太重前輪就轉不動（還會往反方向甩）
		# 上限要固定：如果照「現在的側向加速度」算，煞死了轉不動 → 側向加速度 0 → 又允許煞死（卡住不轉）
		if _steering_now():
			brake = minf(brake, STEER_BRAKE)
	if (t < _override_until and _override == "brake_hard") or t < _crash_until:
		throttle = 0.0
		brake = 1.0
		# 「煞車後往左轉」「（轉彎中）煞車」：正在打方向盤就不能煞死（前輪抓地力全拿去煞，車頭完全轉不動）
		if t >= _crash_until and _steering_now():
			brake = STEER_BRAKE_HARD
	car.cmd_throttle = throttle
	car.cmd_brake = brake
	car.cmd_steer = _steer()
	dbg["v_plan"] = v_target


func _steer() -> float:
	var v := maxf(car.speed, 0.0)
	var ld := clampf(0.3 * v + 4.0, 5.0, 22.0)
	var j := mini(_pi + int(ld / PS), path_pts.size() - 1)
	var rel := path_pts[j] - car.pos
	var f := car.forward()
	var k := 2.0 * rel.dot(Vector2(-f.y, f.x)) / maxf(rel.length_squared(), 1.0)  # 正 = 右
	k = clampf(k, -0.2, 0.2)
	dbg["k"] = k
	var r_des := -k * v
	var ll := CarSim.K_A + CarSim.K_B
	return -atan(ll * k) + 0.45 * (r_des - car.yaw_rate)


func _plan_speed() -> float:
	var v := v_top
	var n := path_pts.size()
	for j in range(_pi, mini(_pi + 260, n), 2):
		var vc := path_vcap[j]
		if vc < v_top:
			v = minf(v, sqrt(vc * vc + 2.0 * a_brake_plan * maxf((j - _pi) * PS - 2.0, 0.0)))
	# 跟車：其他車擋在路線上就跟在後面
	for o in others:
		var oc: CarSim = o
		var rel := oc.pos - car.pos
		var ahead := rel.dot(car.forward())
		if ahead <= 0.0 or ahead > 90.0:
			continue
		var j := mini(_pi + int(ahead / PS), n - 1)
		if path_pts[j].distance_to(oc.pos) > 2.6:
			continue
		var gap := ahead - CAR_LEN - FOLLOW_GAP
		var vo := maxf(oc.vel.dot(car.forward()), 0.0)
		v = minf(v, sqrt(vo * vo + 2.0 * a_brake_plan * gap) if gap > 0.0 else vo * 0.9)
	return v


## 超車、暫時平移：移過去之後還要自己回來、還沒回來。
func _waits_return(m: Dictionary) -> bool:
	return (m["kind"] == "pass" or (m["kind"] == "lane" and m["note"].temp)) and not m["returned"]


## 回到原本的位置（m 已經移過去了）。
func _return(m: Dictionary, say: String) -> void:
	m["returned"] = true
	var amt: float = m["note"].amount if m["kind"] == "lane" else PaceNote.PASS_SHIFT
	var back := {"note": m["note"], "kind": "lane", "dir": -m["dir"], "s0": s_car + 2.0, "amt": amt,
		"returning": true, "returned": true, "pass_car": -1}
	_shape(back)
	maneuvers.append(back)
	_sort()
	_dirty = true
	_say(say)


## 「回來」：最近的平移（暫時的、超車、或做完待在旁邊的）回到原本的位置；還沒開始的就不移了。
func _back() -> void:
	var best := {}
	for m in maneuvers:
		if m["kind"] in ["lane", "pass"] and not m.get("returning", false) and not m["returned"]:
			if best.is_empty() or m["seq"] > best["seq"]:
				best = m
	if not best.is_empty():
		if best["s0"] > s_car:
			maneuvers.erase(best)
			_dirty = true
			_say("好，不移了")
		else:
			_return(best, "好，回來")
		return
	if _last_lane.is_empty():
		_say("現在沒有偏到旁邊啊")
		return
	var n := PaceNote.new()
	n.kind = "lane"
	n.amount = _last_lane["amount"]
	var m := {"note": n, "kind": "lane", "dir": _last_lane["dir"], "s0": s_car, "returned": false, "pass_car": -1}
	_last_lane = {}
	_last_steer = {}
	_return(m, "好，回來")


## 超車：超過對象（對象在車後 6 m）之後，平移回原本的車線。暫時平移：移過去開 TEMP_HOLD 再回來。
func _update_pass() -> void:
	for m in maneuvers.duplicate():
		if not _waits_return(m) or s_car < m["s0"] + m["len"]:
			continue
		if m["kind"] == "lane":
			if s_car >= m["s0"] + m["len"] + TEMP_HOLD:
				_return(m, "回來了")
			continue
		var passed := true
		if m["pass_car"] >= 0 and m["pass_car"] < others.size():
			var o: CarSim = others[m["pass_car"]]
			passed = (o.pos - car.pos).dot(car.forward()) < -6.0
		elif s_car < m["s0"] + m["len"] + 60.0:
			passed = false  # 沒有對象：平移後開 60 m 再回來
		if passed:
			_return(m, "超過了，回來")


# ---------------- 撞車 ----------------

func _check_crash() -> void:
	# 卡在牆邊停住（撞得太慢不算撞車）：一直催油也出不來 → 當成撞車，放回路上
	if started and not _stopped and car.touching_wall and car.speed < 1.0 and _crash_until == -INF:
		_stuck_t += 1.0 / 60.0
		if _stuck_t > STUCK_TIME:
			_stuck_t = 0.0
			stats["crash"] += 1
			_crash_until = car.time + 0.3
			_say("卡在牆上了！")
			_log("crash", {"impact": 0.0, "lateral": snappedf(car.lateral, 0.1), "stuck": true})
	else:
		_stuck_t = 0.0
	if car.bumps > _bumps_seen:
		_bumps_seen = car.bumps
		if car.time >= _crash_until:
			stats["crash"] += 1
			_crash_until = car.time + CRASH_PAUSE
			_say(["撞了！！", "你要我直直撞牆喔！", "牆！！"][stats["crash"] % 3])
			_log("crash", {"impact": snappedf(car.last_impact, 0.1), "lateral": snappedf(car.lateral, 0.1)})
	if _crash_until > -INF and car.time >= _crash_until:
		# 放回路中間，路書清空
		_crash_until = -INF
		var i := car.idx
		car.set_pose(track.pts[i], track.yaws[i], 0.0)
		maneuvers.clear()
		question = {}
		_settle = false
		_last_lane = {}
		_rebase_at_car()
		_say("放回路上了，重新報吧")


func crashing() -> bool:
	return _crash_until > -INF


func on_car_hit(rel_speed: float) -> void:
	stats["car_hit"] += 1
	_say("撞到車了！")
	_log("car_hit", {"rel": snappedf(rel_speed, 0.1)})


# ---------------- 給畫面用 ----------------

## 還沒做完的指令：[{note, dist（離開始還有幾公尺，負 = 進行中）, progress（0..1）}]
func queue() -> Array:
	var out := []
	for m in maneuvers:
		if m.get("returning", false):
			continue
		var d: float = m["s0"] - s_car
		var prog := clampf(-d / m["len"], 0.0, 1.0)
		if prog >= 1.0 and not _waits_return(m):
			continue
		out.append({"note": m["note"], "dist": d, "progress": prog})
	return out


## 路線上 s（絕對里程）那一點的位置；超出範圍回傳 null。
func path_point(s: float) -> Variant:
	var i := int((s - _anchor_s) / PS)
	if i < 0 or i >= path_pts.size():
		return null
	return path_pts[i]


## 還沒開始的指令，在路線上開始的位置（畫標記用）。
func maneuver_starts() -> Array:
	var out := []
	for m in maneuvers:
		if m.get("returning", false) or m["s0"] < s_car:
			continue
		var p: Variant = path_point(m["s0"])
		if p != null:
			out.append({"pos": p, "text": m["note"].describe(false)})
	return out


func _say(s: String) -> void:
	if predicting:
		return
	speech = s
	speech_time = car.time


func _log(kind: String, d: Dictionary) -> void:
	if predicting:
		return
	d["kind"] = kind
	d["t"] = snappedf(car.time, 0.01)
	d["s"] = roundi(s_car)
	events.append(d)


func _action_dict(a: Dictionary) -> Dictionary:
	var d := a.duplicate()
	if d.has("note"):
		d["note"] = d["note"].to_dict()
	return d


## 複製一份（預測用）：車子要先複製好再傳進來。
func clone_onto(c2: CarSim, others2: Array) -> Driver:
	var d2 := Driver.new(c2)
	d2.predicting = true
	d2.others = others2
	for p in ["a_lat_plan", "a_brake_plan", "v_top", "started", "s_car", "_anchor_pos", "_anchor_yaw",
			"_anchor_s", "_pi", "_override", "_override_until", "_stopped", "_crash_until", "_settle"]:
		d2.set(p, get(p))
	d2._bumps_seen = c2.bumps
	for m in maneuvers:
		d2.maneuvers.append(m.duplicate())
	d2.path_pts = path_pts.duplicate()
	d2.path_k = path_k.duplicate()
	d2.path_vcap = path_vcap.duplicate()
	d2._dirty = _dirty
	return d2
