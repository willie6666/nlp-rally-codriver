class_name Driver
extends RefCounted
## 車手 = 領航員的手。
##
## 有報的彎：到入彎點自動做那個彎的標準動作。
##   報「右90」→ 用 90 度彎的標準速度進彎，到入彎點往右打、轉滿 90 度（−25%～+30%）再回正。
##   車手會自己看路做「一點點」修正：
##   - 標準動作之外，最多再多轉／少轉一點（correction）
##   - 煞車最多比報的速度再慢 15%（speed_fix）
##   - 車子已經明顯跑出路面才放棄路書、改自己看路救（通常來不及）
##   - 報對     → 順順過彎
##   - 角度差一級 → 修得回來就慢一點過，修不回來就出去
##   - 速度太快、左右報反、角度差太多 → 修不回來，跑出去
##
## 沒報的彎：車手自己看路開。直線全速（不會因為不知道前面的路就放慢），
##   彎道進入視野（vision 公尺）才臨時煞車、照眼睛看到的轉 → 急彎來不及煞，常常衝出去。
##
## 路書一報出來就綁定到賽道上的某個彎：
##   有距離（「一百後 右90」）→ 綁到離那個距離最近的彎
##   沒距離（「右90」）       → 綁到前方第一個還沒報的彎（正在過、還沒報的彎也算）
##
## 車子是卡丁車物理（car_sim.gd）：車手踩油門／煞車、轉方向盤，抓地力不夠就會滑。

const MAX_QUEUE := 10
const K_HOLD := 1.0 / 400.0  ## 照路書轉完之後照直開，幾乎不修正
const K_COUNTER := 1.0 / 25.0  ## 轉到報的角度範圍內時，可以往回修（出彎甩尾要救得回來）
const K_FREE := 1.0 / 9.0  ## 自己看路開時的最大曲率
const K_RECOVER := 1.0 / 8.0
const TURN_SLACK := 1.3  ## 照路書轉時，最急可以到該角度最小半徑的 1/1.3
const FORCE_FRAC := 0.35  ## 還沒轉到報的角度時，至少要用的曲率（× 1/最小半徑）
const WRONG_PENALTY := 4.0  ## 照錯的路書撞車：車手氣到要多罵你幾秒才肯再開
const DIST_TOL := 45.0  ## 有距離的路書，與實際彎道位置的容許誤差（公尺）
const BIND_RANGE := 700.0  ## 沒講距離的路書，最遠綁到多遠的彎

# ---- 可調參數（難度／角色個性）----
var vision := 18.0  ## 沒報的彎，進到這個距離才看得到（之後還要反應時間才煞車）
var lookahead := 30.0  ## 方向盤追線的最遠預視距離
var reaction := 0.35  ## 聽到路書到開始照做的時間
var a_lat_plan := 14.5  ## 由角度換算過彎速度用的側向加速度（前輪抓地約 16.8）
var a_brake_plan := 12.5  ## 規劃煞車距離用的減速度（實際最大約 16）
var v_top := 80.0  ## 不設限：極速由引擎決定（約 250 km/h）
var correction := 1.0 / 80.0  ## 標準動作之外，車手自己最多再修多少曲率（1/公尺）
var speed_fix := 0.85  ## 看到彎比報的急，最多煞到報的速度的幾倍
var abort_margin := 2.0  ## 衝出路面（含路肩）超過幾公尺才放棄路書

var track: Track
var car: CarSim
var notes: Array[PaceNote] = []  ## 已綁定、還沒過完的路書（依距離排序）
var active: PaceNote = null  ## 目前正在過、或下一個彎的路書（沒報就是 null）
var active_corner := -1
var odo := 0.0
var started := false  ## 說「出發」或報第一條路書才開始

## 正在執行的路書
var executing: PaceNote = null
var exec_turned := 0.0  ## 已經往報的方向轉了幾度
var _exec_entered := false
var _exec_start := 0.0
var _exec_exit_odo := INF  ## 出彎時的里程
var _exec_mismatch := false  ## 路書和路對不上（轉完了路還在彎，或路直了還沒轉完）
var _hold_until := -INF  ## 照直開到這個里程（目前不用）
var _aborted: PaceNote = null  ## 車手放棄照做的路書（改自己看路救）
var _surprise_at := INF  ## 看到沒報的彎的時間

var _order: Array = []  ## 彎道依起點排序
var _last_idx := 0
var _in_corner := -1
var _last_note: PaceNote = null
var _override := ""
var _override_until := -INF
var _nudge_lat := 0.0
var _nudge_until := -INF
var _stopped := false
var _bumps_seen := 0
var _recovering := false
var _recover_start := 0.0
var _recover_pause := 1.0
var _recover_corner := -1
var _stuck_time := 0.0
var _surprised := -1  ## 已經喊過「沒報？！」的彎
var predicting := false  ## 預測用的分身不說話、不記錄

var speech := ""
var speech_time := -INF
var events: Array[Dictionary] = []
var stats := {"matched": 0, "unannounced": 0, "wrong_dir": 0, "angle_small": 0, "angle_big": 0, "crash": 0, "wrong_crash": 0, "reset": 0}
var dbg := {}


func _init(c: CarSim) -> void:
	car = c
	track = c.track
	car.auto_drive = true
	_order = range(track.corners.size())
	_order.sort_custom(func(a, b): return track.corners[a]["start"] < track.corners[b]["start"])
	reset()


func reset() -> void:
	notes.clear()
	active = null
	active_corner = -1
	executing = null
	odo = 0.0
	started = false
	_last_idx = car.idx
	_bumps_seen = car.bumps
	var ci := track.corner_info(car.idx)
	_in_corner = ci["id"] if not ci.is_empty() and ci["inside"] else -1
	_last_note = null
	_override = ""
	_stopped = false
	_recovering = false
	_surprised = -1
	_hold_until = -INF
	speech = ""
	events.clear()
	for k in stats:
		stats[k] = 0


# ---------------- 領航員的輸入 ----------------

func apply(actions: Array) -> void:
	for a in actions:
		match a["type"]:
			"note":
				add_note(a["note"])
			"cmd":
				_command(a["cmd"])
			"fix":
				_fix(a["fix"])
			"chat":
				_say("蛤？")
	_log("input", {"actions": actions.map(_action_dict)})


func add_note(n: PaceNote) -> void:
	n.odo_at_call = odo
	n.active_at = car.time + reaction
	started = true
	_stopped = false
	if n.kind == "straight":
		_say("直線 %d，收到" % roundi(n.dist))
		return
	var cid := _bind_target(n)
	if cid < 0:
		_say("%d 公尺那邊沒有彎啊？" % roundi(n.dist) if n.dist >= 0.0 else "前面沒有彎了？")
		return
	n.corner = cid
	var old := note_for(cid)
	if old != null:
		notes.erase(old)
		if executing == old:
			executing = n  # 過彎中改口：照新的角度繼續
	if notes.size() >= MAX_QUEUE:
		_say("太多了記不住！")
		return
	notes.append(n)
	_sort_notes()
	_last_note = n
	if old != null:
		_say("改成" + n.describe(false))
	elif _in_corner == cid:
		_say(n.describe(false) + "！")
	else:
		_say(n.describe(false) + "，收到")


## 這條路書要綁到哪個彎。
func _bind_target(n: PaceNote) -> int:
	if n.dist >= 0.0:
		var best := -1
		var best_err := INF
		for cid in _order:
			if cid == _in_corner:
				continue
			var err := absf(corner_dist(cid) - n.dist)
			if err < best_err:
				best_err = err
				best = cid
		return best if best_err <= maxf(DIST_TOL, n.dist * 0.3) else -1
	for cid in corners_ahead():
		if note_for(cid) == null:
			return cid if corner_dist(cid) <= BIND_RANGE else -1
	return -1


## 前方的彎（正在過的排第一），依距離排序。
func corners_ahead() -> Array:
	var out := _order.duplicate()
	out.sort_custom(func(a, b): return corner_dist(a) < corner_dist(b))
	return out


## 到彎道起點的距離；正在過的彎是 0。
func corner_dist(cid: int) -> float:
	if cid == _in_corner:
		return 0.0
	return track.dist_along(car.idx, track.corners[cid]["start"])


func note_for(cid: int) -> PaceNote:
	for n in notes:
		if n.corner == cid:
			return n
	return null


func _sort_notes() -> void:
	notes.sort_custom(func(a, b): return corner_dist(a.corner) < corner_dist(b.corner))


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
		"nudge_left", "nudge_right":
			_nudge_lat = -3.0 if cmd == "nudge_left" else 3.0
			_nudge_until = t + 1.2
			_say("往" + ("左" if cmd == "nudge_left" else "右") + "！")


func _fix(fix: String) -> void:
	var target: PaceNote = _last_note if _last_note != null and _last_note in notes else active
	if target == null:
		_say("要改哪一個？")
		return
	match fix:
		"cancel":
			notes.erase(target)
			if executing == target:
				executing = null
			_last_note = null
			_say("好，那條不算")
		"flip":
			target.dir = -target.dir
			_say("喔，是" + ("左" if target.dir > 0 else "右") + "邊")
		"tighter":
			target.angle = PaceNote.step_angle(target.angle, 1)
			target.angle_given = true
			_say("轉多一點，%s" % target.describe(false))
		"looser":
			target.angle = PaceNote.step_angle(target.angle, -1)
			target.angle_given = true
			_say("轉少一點，%s" % target.describe(false))


# ---------------- 每一幀 ----------------

func step(dt: float) -> void:
	var n := track.n
	odo += (wrapi(car.idx - _last_idx + n / 2, 0, n) - n / 2) * track.ds
	_last_idx = car.idx
	_update_corners()
	_update_exec(dt)
	_check_crash(dt)

	var t := car.time
	var v_target := _plan_speed()
	if t < _override_until and _override == "slow":
		v_target *= 0.7
	if not started or _stopped:
		v_target = 0.0
	if _recovering:
		v_target = minf(v_target, 6.0)
	var err := v_target - car.speed
	var throttle := clampf(err * 0.6, 0.0, 1.0)
	# 轉彎中側向吃緊時收油（像真的車手一樣，不會彎中全油門）
	var a_lat := absf(car.yaw_rate * car.speed)
	throttle *= clampf(1.0 - pow(a_lat / a_lat_plan, 2.0), 0.15, 1.0)
	var brake := clampf(-err * 0.35, 0.0, 1.0)
	if (t < _override_until and _override == "brake_hard") or (_recovering and t - _recover_start < _recover_pause):
		throttle = 0.0
		brake = 1.0
	car.cmd_throttle = throttle
	car.cmd_brake = brake
	car.cmd_steer = _steer()
	dbg["v_plan"] = v_target


## 開始／結束執行路書，並累計已經轉了幾度。
func _update_exec(dt: float) -> void:
	if _recovering:
		executing = null
		return
	if executing == null:
		if active != null and active != _aborted and corner_dist(active_corner) <= maxf(4.0, car.speed * 0.25):
			executing = active
			_hold_until = -INF
			_exec_exit_odo = INF
			_exec_mismatch = false
			exec_turned = 0.0
			_exec_entered = false
			_exec_start = car.time
		return
	exec_turned += rad_to_deg(car.yaw_rate * dt) * executing.dir
	if _in_corner == executing.corner:
		_exec_entered = true
	# 已經明顯跑出路面、而且還在往外跑 → 放棄路書，自己看路救
	var lat_v := car.vel.dot(track.right(car.idx))
	var edge := track.half_width + track.curb_width + abort_margin
	if absf(car.lateral) > edge and car.lateral * lat_v > 0.0:
		_aborted = executing
		executing = null
		_exec_mismatch = true
		_surprised = active_corner
		_surprise_at = car.time
		_say(["不對！", "跟你說的不一樣！", "哇哇哇！"][stats["crash"] % 3])
		_log("abort", {"corner": _aborted.corner, "turned": snappedf(exec_turned, 1.0)})
		return
	var lo := executing.turn_lo()
	var hi := executing.turn_hi()
	var out_of_corner := _exec_entered and _in_corner != executing.corner
	if out_of_corner and _exec_exit_odo == INF:
		_exec_exit_odo = odo
	if (exec_turned >= hi and _in_corner == executing.corner) or (out_of_corner and exec_turned < lo):
		_exec_mismatch = true
	# 轉夠了、出彎、車身跟路對齊（或出彎後 25 m 還沒對齊）→ 結束，開始照直開
	var aligned := absf(rad_to_deg(track.heading_error(car.yaw, car.idx))) < 6.0
	var settled := out_of_corner and exec_turned >= lo and (aligned or odo - _exec_exit_odo > 25.0)
	if settled or (exec_turned >= hi and _in_corner != executing.corner) or car.time - _exec_start > 20.0:
		executing = null
		# 路書和路對不上：車手相信你，照直開一段（衝出去）；對得上就繼續看路開
		_hold_until = -INF


## 方向：追前方的中心線；執行路書時，曲率被路書的方向和角度限制住。
func _steer() -> float:
	var v := maxf(car.speed, 0.0)
	var ld := clampf(0.4 * v + 5.0, 5.0, lookahead)
	var i := (car.idx + int(ld / track.ds)) % track.n
	var lat := _nudge_lat if car.time < _nudge_until else 0.0
	var target := track.pts[i] + track.right(i) * lat
	var rel := target - car.pos
	var f := car.forward()
	var k := 2.0 * rel.dot(Vector2(-f.y, f.x)) / maxf(rel.length_squared(), 1.0)  # 正 = 右
	if _recovering:
		k = clampf(k, -K_RECOVER, K_RECOVER)
	elif executing != null:
		var s := -float(executing.dir)  # 曲率往報的方向為正
		var kd := k * s
		var r := executing.r_min()
		var lo := executing.turn_lo()
		var hi := executing.turn_hi()
		if exec_turned < lo:
			kd = clampf(kd, FORCE_FRAC / r, TURN_SLACK / r)  # 還沒轉夠：一定要繼續轉
		elif exec_turned < hi:
			kd = clampf(kd, -K_COUNTER, TURN_SLACK / r)  # 轉夠了：可以順著路收方向
		else:
			kd = clampf(kd, -K_COUNTER, correction)  # 轉完你說的角度：回正，路還在彎只能多轉一點點
		k = kd * s
	elif odo < _hold_until:
		k = clampf(k, -K_HOLD, K_HOLD)  # 轉完了，相信前面是直線
	else:
		k = clampf(k, -K_FREE, K_FREE)
	dbg["k"] = k
	# 前輪角 = 幾何角度 + 依偏航率誤差修正（會自動反打方向盤救甩尾）
	var r_des := -k * v
	var ll := CarSim.K_A + CarSim.K_B
	return -atan(ll * k) + 0.45 * (r_des - car.yaw_rate)


func note_speed(note: PaceNote) -> float:
	var v := sqrt(a_lat_plan * note.r_min())
	if note.has_mod("caution"):
		v *= 0.9
	return v


## 速度：報了的彎照路書的角度提前煞車；沒報的彎全速，看到才臨時煞。
func _plan_speed() -> float:
	var v := v_top
	if executing != null:
		v = minf(v, note_speed(executing))
		# 進彎後看到比報的急：反應過來後最多再煞 15%
		if car.time - _exec_start >= reaction:
			var r_eye := _radius_seen()
			v = minf(v, maxf(sqrt(a_lat_plan * r_eye), note_speed(executing) * speed_fix))
		return v
	for note in notes:
		if car.time < note.active_at or note == _aborted:
			continue
		var vn := note_speed(note)
		var d := corner_dist(note.corner)
		v = minf(v, sqrt(vn * vn + 2.0 * a_brake_plan * maxf(d - 3.0, 0.0)))
	# 沒報的彎：進入視野才看得到，反應過來才照眼睛估的半徑煞車
	if (active == null or active == _aborted) and active_corner >= 0 and corner_dist(active_corner) <= vision:
		if _surprised != active_corner:
			_surprised = active_corner
			_surprise_at = car.time
			if _in_corner != active_corner:
				_say(["沒報？！", "彎！彎！", "這什麼彎啊！"][active_corner % 3])
		if car.time - _surprise_at >= reaction:
			v = minf(v, sqrt(a_lat_plan * _radius_seen()))
	return v


## 眼睛看得到的範圍（vision）內最急的半徑。
func _radius_seen() -> float:
	var r_seen := INF
	for j in range(0, int(vision / track.ds), 2):
		r_seen = minf(r_seen, track.radius_at((car.idx + j) % track.n))
	return r_seen


# ---------------- 撞牆與復位 ----------------

func _check_crash(dt: float) -> void:
	if car.bumps > _bumps_seen:
		_bumps_seen = car.bumps
		if not _recovering:
			stats["crash"] += 1
			_recovering = true
			_recover_start = car.time
			# 撞得越正、越快，愣得越久（修車）
			_recover_pause = clampf(0.5 + 0.3 * car.last_impact, 1.0, 6.0)
			var ci := track.corner_info(car.idx)
			_recover_corner = ci["id"] if not ci.is_empty() else -1
			_stuck_time = 0.0
			var said: PaceNote = executing if executing != null else active
			if said != null and not _note_correct(said):
				_recover_pause += WRONG_PENALTY
				stats["wrong_crash"] += 1
			_say(_crash_line(said))
			_log("crash", {"corner": active_corner, "impact": snappedf(car.last_impact, 0.1),
				"said": said.to_dict() if said != null else {}})
			executing = null
	if not _recovering:
		# 沒撞到但停在草地上動不了：也推回賽道
		_stuck_time = _stuck_time + dt if started and not _stopped and absf(car.speed) < 0.5 and car.on_grass else 0.0
		if _stuck_time > 2.0:
			_push_back()
		return
	_stuck_time = _stuck_time + dt if absf(car.speed) < 0.5 else 0.0
	var aligned := absf(track.heading_error(car.yaw, car.idx)) < deg_to_rad(15.0) and absf(car.lateral) < track.half_width
	var corner_done := _recover_corner < 0 or _in_corner != _recover_corner
	var paused := car.time - _recover_start > _recover_pause
	if aligned and corner_done and paused:
		_recovering = false
	elif (_stuck_time > 2.0 and paused) or car.time - _recover_start > _recover_pause + 9.0:
		_push_back()


## 卡住了：工作人員把車推回賽道
func _push_back() -> void:
	var i := (car.idx + 3) % track.n
	car.set_pose(track.pts[i], track.yaws[i], 0.0)
	_last_idx = car.idx
	_recovering = false
	executing = null
	_stuck_time = 0.0
	stats["reset"] += 1
	_say("被推回賽道了…")


## 這條路書和它綁定的彎相符嗎（方向一樣、角度同一類）。
func _note_correct(said: PaceNote) -> bool:
	var gold := PaceNote.from_corner(track.corners[said.corner])
	return said.dir == gold.dir and PaceNote.angle_class(said.angle) == gold.angle


func _crash_line(said: PaceNote) -> String:
	if said == null:
		return ["沒報啦！來不及！", "你沒講啊！", "看到就來不及了！"][stats["crash"] % 3]
	var gold := PaceNote.from_corner(track.corners[said.corner])
	if said.dir != gold.dir:
		return "你說%s邊的！！你到底會不會看地圖！" % ("左" if said.dir > 0 else "右")
	if gold.angle > PaceNote.angle_class(said.angle):
		return "你說%s，根本不只！害死我了！" % said.describe(false)
	if gold.angle < PaceNote.angle_class(said.angle):
		return "你說%s，哪有那麼多！亂報！" % said.describe(false)
	return "%s？我照做了啊！" % said.describe(false)


# ---------------- 彎道進出 ----------------

func _update_corners() -> void:
	var ci := track.corner_info(car.idx)
	if ci.is_empty():
		return
	var cid: int = ci["id"]
	var now_in := cid if ci["inside"] else -1
	if _in_corner >= 0 and now_in != _in_corner:
		_on_corner_exit(_in_corner)
	_in_corner = now_in
	active_corner = cid
	active = note_for(cid)
	if active != null and car.time < active.active_at:
		active = null


func _on_corner_exit(cid: int) -> void:
	var note := note_for(cid)
	var gold := PaceNote.from_corner(track.corners[cid])
	if note == null:
		stats["unannounced"] += 1
		_log("exit", {"corner": cid, "said": {}, "gold": gold.to_dict()})
		return
	notes.erase(note)
	var said_class := PaceNote.angle_class(note.angle)
	if note.dir != gold.dir:
		stats["wrong_dir"] += 1
	elif said_class < gold.angle:
		stats["angle_small"] += 1
	elif said_class > gold.angle:
		stats["angle_big"] += 1
	else:
		stats["matched"] += 1
		if not _recovering:
			_say(["好報！", "漂亮", "順！", "準"][cid % 4])
	_log("exit", {"corner": cid, "said": note.to_dict(), "gold": gold.to_dict()})


# ---------------- 預測（畫預定路線） ----------------

## 用目前的路書，模擬接下來 seconds 秒車子會怎麼走。回傳 {points, crash}。
func predict(seconds: float, dt := 1.0 / 30.0) -> Dictionary:
	var c2 := CarSim.new(track)
	for p in ["pos", "yaw", "speed", "idx", "lateral", "time", "bumps", "last_bump_time",
			"vel", "yaw_rate", "delta_f", "on_grass", "touching_wall"]:
		c2.set(p, car.get(p))
	var d2 := Driver.new(c2)
	d2.predicting = true
	for p in ["vision", "lookahead", "reaction", "a_lat_plan", "a_brake_plan", "v_top", "_hold_until", "_surprise_at", "_aborted", "correction", "speed_fix", "abort_margin",
			"active", "active_corner", "odo", "started", "_in_corner",
			"executing", "exec_turned", "_exec_entered", "_exec_start", "_exec_exit_odo", "_exec_mismatch",
			"_override", "_override_until", "_nudge_lat", "_nudge_until",
			"_stopped", "_recovering", "_recover_start", "_recover_pause", "_recover_corner", "_surprised"]:
		d2.set(p, get(p))
	d2.notes = notes.duplicate()
	d2._last_idx = c2.idx
	d2._bumps_seen = c2.bumps
	var pts := PackedVector2Array([c2.pos])
	var crash := -1
	for k in int(seconds / dt):
		d2.step(dt)
		c2.step(dt)
		if k % 2 == 1:
			pts.append(c2.pos)
		if c2.bumps > car.bumps:
			crash = pts.size()
			pts.append(c2.pos)
			break
	return {"points": pts, "crash": crash}


# ---------------- 其他 ----------------

func _say(text: String) -> void:
	if predicting:
		return
	speech = text
	speech_time = car.time


func _log(kind: String, data: Dictionary) -> void:
	if predicting:
		return
	data["t"] = snappedf(car.time, 0.01)
	data["odo"] = roundi(odo)
	data["kind"] = kind
	events.append(data)


func _action_dict(a: Dictionary) -> Dictionary:
	var d := a.duplicate()
	if d.has("note"):
		d["note"] = d["note"].to_dict()
	return d
