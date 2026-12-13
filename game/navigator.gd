class_name Navigator
extends RefCounted
## 自動領航員（示範模式、基準測試用）：看賽道，講出「N後左/右θ」「靠左/右x」這種指令文字。
## 做法：沿車子目前的路線直直往前看，路偏離超過 LAT_OK 的地方就是要轉的地方；
## 在那附近試不同的開始距離和角度（車手轉彎的半徑由角度決定），挑整段離中心線最近的一組。
##
## mode：oracle（最好的指令）、late／early（開始點晚／早 LATE m）、
##       angle_small／angle_big（角度 ×0.67／×1.5）、flip（左右講反）、none（只說出發）

const LAT_OK := 2.0  ## 直開時離中心線超過這個距離，就要轉了
const LOOK := 260.0  ## 往前看多遠
const LATE := 15.0
const STEP := 3.0  ## 評估路線的取樣間隔

var world: RaceWorld
var track: Track
var mode := "oracle"
var _next_time := 0.0


func _init(w: RaceWorld, m := "oracle") -> void:
	world = w
	track = w.track
	mode = m


## 每一步呼叫；有話要說就回傳 {text: 講的話, actions: 直接給車手的指令}，沒有回傳 {}。
## 自動領航員是看賽道算出來的「標準答案」，不經過語言理解：文字只是顯示用。
func tick() -> Dictionary:
	var drv := world.driver
	var car := world.car
	if car.time < _next_time or drv.crashing():
		return {}
	_next_time = car.time + 0.25
	if not drv.started:
		return {"text": "出發", "actions": [{"type": "cmd", "cmd": "go"}]}
	if mode == "none":
		return {}
	for m in drv.maneuvers:
		if m["s0"] + m["len"] > drv.s_car - 1.0:
			return {}  # 還有指令沒做完
	if drv.path_pts.size() < 2:
		return {}
	var p0 := drv.path_pts[drv._pi]
	var dvec := drv.path_pts[mini(drv._pi + 1, drv.path_pts.size() - 1)] - p0
	var yaw0 := atan2(-dvec.x, -dvec.y)
	var i0 := track.project(p0, car.idx)
	var lat0 := track.lateral(p0, i0)
	# 直開：第一個偏離太多的地方
	var s_hit := -1.0
	var idx := i0
	var s := 0.0
	while s < LOOK:
		var q := p0 + Vector2(-sin(yaw0), -cos(yaw0)) * s
		idx = track.project(q, idx)
		if absf(track.lateral(q, idx)) > LAT_OK + absf(lat0) * 0.5 and absf(track.lateral(q, idx)) > LAT_OK:
			s_hit = s
			break
		s += STEP
	if s_hit < 0.0:
		# 前面直的夠長：順便把車拉回中間
		if absf(lat0) > LAT_OK and absf(rad_to_deg(track.heading_error(yaw0, i0))) < 4.0:
			var amt := clampi(roundi(absf(lat0)), 1, 10)
			var ln := _note("lane", 1 if lat0 > 0.0 else -1, 0.0)
			ln.amount = amt
			return {"text": "靠%s%d公尺" % ["左" if lat0 > 0.0 else "右", amt], "actions": [{"type": "note", "note": ln}]}
		return {}
	var best := _best_turn(p0, yaw0, i0, s_hit)
	if best.is_empty():
		return {}
	var d: float = best["d"]
	var ang: int = best["angle"]
	var dir: int = best["dir"]
	match mode:
		"late":
			d += LATE
		"early":
			d = maxf(d - LATE, 0.0)
		"angle_small":
			ang = maxi(5, roundi(ang * 0.67 / 5.0) * 5)
		"angle_big":
			ang = mini(200, roundi(ang * 1.5 / 5.0) * 5)
		"flip":
			dir = -dir
	var side := "左" if dir > 0 else "右"
	var dd := maxi(roundi(d / 5.0) * 5, 0)
	var n := _note("corner", dir, dd)
	n.angle = ang
	var text := "現在%s%d" % [side, ang] if dd <= 0 else "%d後%s%d" % [dd, side, ang]
	return {"text": text, "actions": [{"type": "note", "note": n}]}


func _note(kind: String, dir: int, dist: float) -> PaceNote:
	var n := PaceNote.new()
	n.exact = true
	n.kind = kind
	n.dir = dir
	n.dist = dist
	return n


## 找最好的（開始距離, 角度, 方向）：兩個方向、一串角度、一串開始距離都試，挑離中心線最近的。
func _best_turn(p0: Vector2, yaw0: float, i0: int, s_hit: float) -> Dictionary:
	# 估計要轉多少：從 s_hit 往前走到方向不再變（第一個彎結束）
	var j := (i0 + int(s_hit / track.ds)) % track.n
	var calm := 0.0
	var walked := 0.0
	while walked < 250.0:
		j = (j + 1) % track.n
		walked += track.ds
		calm = calm + track.ds if absf(track.curvature(j)) < 0.003 else 0.0
		if calm > 12.0:
			break
	var est := rad_to_deg(wrapf(track.yaws[j] - yaw0, -PI, PI))
	var cands := {}
	for a in range(5, 65, 5):
		cands[a] = true
		cands[-a] = true
	for da in range(-20, 25, 5):
		var a := roundi(est / 5.0) * 5 + da
		if absf(a) >= 5 and absf(a) <= 200:
			cands[a] = true
	var best := {}
	var best_cost := INF
	for a in cands:
		var ang := absi(a)
		var dir := 1 if a > 0 else -1
		var note := PaceNote.new()
		note.angle = ang
		var r := note.radius()
		var arc := deg_to_rad(ang) * r
		var d := maxf(s_hit - arc - 40.0, 0.0)
		while d <= s_hit + 10.0:
			var c := _cost(p0, yaw0, i0, d, deg_to_rad(ang) * dir, r)
			if c < best_cost:
				best_cost = c
				best = {"d": d, "angle": ang, "dir": dir, "cost": c}
			d += 3.0
	return best


## 照「直開 d、轉 ang（半徑 r）、再直開 40 m」走，離中心線最遠多少（加上最後的偏移和方向誤差）。
func _cost(p0: Vector2, yaw0: float, i0: int, d: float, ang: float, r: float) -> float:
	var arc := absf(ang) * r
	var total := d + arc + 40.0
	var pos := p0
	var psi := yaw0
	var idx := i0
	var worst := 0.0
	var s := 0.0
	var lat := 0.0
	while s < total:
		var h := STEP
		if s >= d and s < d + arc:
			var dp := signf(ang) * minf(h, d + arc - s) / r
			psi += dp * 0.5
			pos += Vector2(-sin(psi), -cos(psi)) * h
			psi += dp * 0.5
		else:
			pos += Vector2(-sin(psi), -cos(psi)) * h
		s += h
		idx = _proj(pos, idx)
		lat = track.lateral(pos, idx)
		worst = maxf(worst, absf(lat))
		if worst > 25.0:
			return 1e6
	var herr := absf(rad_to_deg(track.heading_error(psi, idx)))
	return worst + 0.5 * absf(lat) + 0.15 * herr


## 只在附近找的投影（每步只走 3 m，往前後找幾格就夠）。
func _proj(pos: Vector2, hint: int) -> int:
	var best := hint
	var best_d := pos.distance_squared_to(track.pts[hint])
	for k in range(-3, 9):
		var i := wrapi(hint + k, 0, track.n)
		var d := pos.distance_squared_to(track.pts[i])
		if d < best_d:
			best_d = d
			best = i
	return best
