class_name Track
extends RefCounted
## 賽道幾何（純計算，不含畫面）。座標用 Vector2(x, z)，對應 3D 的 (x, 0, z)。
## 往前（yaw = 0）是 -z；yaw 增加 = 往左轉；lateral 正 = 在中心線右側。

## 控制點（公尺），依行進方向排列，形成封閉迴圈，約 1.1 km。
const CONTROL_POINTS: Array[Vector2] = [
	Vector2(0, 0), Vector2(0, -180), Vector2(30, -250), Vector2(100, -270),
	Vector2(160, -230), Vector2(150, -160), Vector2(200, -110), Vector2(270, -120),
	Vector2(300, -60), Vector2(260, 0), Vector2(180, 10), Vector2(120, 60),
	Vector2(50, 70), Vector2(14, 58), Vector2(0, 28),
]

var half_width := 7.0  ## 路面半寬
var curb_width := 1.2  ## 路肩寬（路面外的紅白條，之後是草地）
var wall_offset := 22.0  ## 牆離中心線的最大距離（路面外是一大片草地）
var wall_l := PackedFloat32Array()  ## 每點左牆距離（急彎內側會縮短，牆才不會自己交疊）
var wall_r := PackedFloat32Array()

var pts := PackedVector2Array()
var tangents := PackedVector2Array()
var yaws := PackedFloat32Array()  ## 每點切線方向的 yaw
var n := 0
var ds := 1.0  ## 相鄰取樣點的距離
var length := 0.0

## 彎道：{start, end, dir(1 左 / -1 右), angle_deg}
var corners: Array[Dictionary] = []
var _corner_of := PackedInt32Array()  ## 每點所在的彎道，-1 表示不在彎內
var _next_corner := PackedInt32Array()  ## 每點的「目前或下一個」彎道


func _init(points: Array[Vector2] = CONTROL_POINTS, step := 1.0, with_walls := true) -> void:
	var curve := Curve3D.new()
	curve.bake_interval = 0.25
	var m := points.size()
	for i in m + 1:  # 多加一次起點以閉合
		var p := points[i % m]
		var h := (points[(i + 1) % m] - points[(i - 1 + m) % m]) * 0.18
		curve.add_point(Vector3(p.x, 0, p.y), Vector3(-h.x, 0, -h.y), Vector3(h.x, 0, h.y))
	length = curve.get_baked_length()
	n = int(length / step)
	ds = length / n
	for i in n:
		var q := curve.sample_baked(i * ds, true)
		pts.append(Vector2(q.x, q.z))
	for i in n:
		var t := (pts[(i + 1) % n] - pts[(i - 1 + n) % n]).normalized()
		tangents.append(t)
		yaws.append(atan2(-t.x, -t.y))
	_find_corners()
	if with_walls:
		_compute_walls()


## 牆距：彎道內側不能超過該處轉彎半徑（否則內牆會折疊），前後 30 m 取最小值讓牆平順。
func _compute_walls() -> void:
	var raw_l := PackedFloat32Array()
	var raw_r := PackedFloat32Array()
	raw_l.resize(n)
	raw_r.resize(n)
	for i in n:
		var k := curvature(i)
		var lim := clampf(0.75 / maxf(absf(k), 1e-4), half_width + curb_width + 2.0, wall_offset)
		raw_l[i] = lim if k > 0.0 else wall_offset
		raw_r[i] = lim if k < 0.0 else wall_offset
	var w := int(30.0 / ds)
	wall_l.resize(n)
	wall_r.resize(n)
	for i in n:
		var ml := wall_offset
		var mr := wall_offset
		for j in range(-w, w + 1):
			var q := (i + j + n) % n
			ml = minf(ml, raw_l[q])
			mr = minf(mr, raw_r[q])
		wall_l[i] = ml
		wall_r[i] = mr


## 第 i 點、側邊 side（正 = 右）的牆離中心線距離。
func wall_at(i: int, side: float) -> float:
	return wall_r[i] if side > 0.0 else wall_l[i]


func is_grass(i: int, lat: float) -> bool:
	return absf(lat) > half_width + curb_width


## 隨機產生封閉賽道：繞中心一圈，半徑由幾個平滑的波疊加而成（星形，不會自己交叉）。
## 產生後檢查最小半徑與相鄰路段距離，不合格就換種子重來。
static func generate(seed_value: int, r0 := 260.0) -> Track:
	for attempt in 5000:
		var rng := RandomNumberGenerator.new()
		rng.seed = seed_value * 10000 + attempt
		var waves := []
		for h in [3, 5, 7, 9, 11]:
			waves.append([h, rng.randf_range(0.04, 0.24) * 5.0 / h, rng.randf_range(0.0, TAU)])
		var pts: Array[Vector2] = []
		var m := 56
		for i in m:
			var a := TAU * i / m
			var r := 1.0
			for w in waves:
				r += w[1] * sin(w[0] * a + w[2])
			pts.append(Vector2(cos(a), -sin(a)) * r0 * r)
		var t := Track.new(pts, 1.0, false)  # 先不算牆，篩選比較快
		if not t.is_valid():
			continue
		# 起點移到最長直線的中間（不要一出發就在彎裡）
		var best_gap := -1.0
		var mid := Vector2.ZERO
		for c in t.corners:
			var nxt := t._next_corner[(c["end"] + 1) % t.n]
			var gap := t.dist_along(c["end"], t.corners[nxt]["start"])
			if gap > best_gap:
				best_gap = gap
				mid = t.pts[(c["end"] + int(gap / t.ds / 2.0)) % t.n]
		var k0 := 0
		for i in pts.size():
			if pts[i].distance_to(mid) < pts[k0].distance_to(mid):
				k0 = i
		var rot: Array[Vector2] = []
		for i in pts.size():
			rot.append(pts[(k0 + i) % pts.size()])
		var t2 := Track.new(rot, 1.0, false)
		if t2.is_valid() and t2.corner_info(0).get("dist", 0) > 40:
			t2._compute_walls()
			t2.seed_used = seed_value * 10000 + attempt
			return t2
	push_warning("找不到合格的隨機賽道，改用預設賽道")
	return Track.new()


var seed_used := -1


## 合格：每個彎最小半徑 ≥ 14 m，而且不相鄰的路段至少相隔 2.5 倍牆距。
func is_valid() -> bool:
	if corners.size() < 8:
		return false
	for c in corners:
		# 同一類角度的彎，半徑不能比標準更急（報對角度就一定過得去）
		var cls := PaceNote.angle_class(absi(c["angle_deg"]))
		if c["min_radius"] < PaceNote.R_MIN[cls] * 0.9:
			return false
		if PaceNote.near_class_boundary(c["angle_deg"]):
			return false
	var step := maxi(1, int(4.0 / ds))
	var min_gap := wall_offset * 2.0 + 4.0
	for i in range(0, n, step):
		for j in range(i + step, n, step):
			if minf(dist_along(i, j), dist_along(j, i)) < 80.0:
				continue
			if pts[i].distance_to(pts[j]) < min_gap:
				return false
	return true


func right(i: int) -> Vector2:
	var t := tangents[i]
	return Vector2(-t.y, t.x)


func lateral(pos: Vector2, i: int) -> float:
	return (pos - pts[i]).dot(right(i))


## 每公尺的方向變化（rad/m），正 = 往左彎。
func curvature(i: int) -> float:
	var w := 3
	return wrapf(yaws[(i + w) % n] - yaws[(i - w + n) % n], -PI, PI) / (2 * w * ds)


func heading_error(yaw: float, i: int) -> float:
	## 正 = 車頭偏左
	return wrapf(yaw - yaws[i], -PI, PI)


## 找離 pos 最近的取樣點。hint >= 0 時只在附近找（快很多）。
func project(pos: Vector2, hint := -1) -> int:
	var best := 0
	var best_d := INF
	if hint < 0:
		for i in n:
			var d := pos.distance_squared_to(pts[i])
			if d < best_d:
				best_d = d
				best = i
		return best
	for k in range(-25, 26):
		var i := wrapi(hint + k, 0, n)
		var d := pos.distance_squared_to(pts[i])
		if d < best_d:
			best_d = d
			best = i
	return best


## 從 pos 沿 yaw 方向前進，幾公尺後會撞牆；max_d 內不會撞就回傳 -1。
func wall_ahead(pos: Vector2, yaw: float, hint: int, max_d: float, lim: float) -> float:
	var fwd := Vector2(-sin(yaw), -cos(yaw))
	var h := hint
	var d := 1.0
	while d <= max_d:
		var p := pos + fwd * d
		h = project(p, h)
		if absf(lateral(p, h)) > lim + 0.2:  # 已貼牆但平行時不算
			return d
		d += 1.0
	return -1.0


## 目前所在或前方下一個彎道的資訊。
func corner_info(i: int) -> Dictionary:
	var c := _next_corner[i]
	if c < 0:
		return {}
	var cor := corners[c]
	var inside := _corner_of[i] == c
	var dist: float
	if inside:
		dist = wrapi(cor["end"] - i, 0, n) * ds
	else:
		dist = wrapi(cor["start"] - i, 0, n) * ds
	return {
		"id": c,
		"inside": inside,
		"dir": cor["dir"],
		"angle": cor["angle_deg"],
		"dist": roundi(dist),
		"min_radius": cor["min_radius"],
	}


## 以 ±5 m 方向變化估計的局部轉彎半徑（公尺）。
func radius_at(i: int) -> float:
	var win := maxi(1, int(5.0 / ds))
	var d := absf(wrapf(yaws[(i + win) % n] - yaws[(i - win + n) % n], -PI, PI))
	return (2 * win * ds) / maxf(d, 1e-4)


## 沿賽道從 a 往前到 b 的距離（公尺）。
func dist_along(a: int, b: int) -> float:
	return wrapi(b - a, 0, n) * ds


static func severity(angle_deg: float) -> String:
	var a := absf(angle_deg)
	if a < 45:
		return "緩彎"
	if a < 100:
		return "中彎"
	if a < 150:
		return "急彎"
	return "髮夾彎"


func _find_corners() -> void:
	# 每點前後 5 m 的方向變化；超過門檻就算在彎內
	var win := maxi(1, int(5.0 / ds))
	var thr := deg_to_rad(6.0) * (2 * win * ds) / 10.0
	var lab := PackedInt32Array()
	lab.resize(n)
	for i in n:
		var d := wrapf(yaws[(i + win) % n] - yaws[(i - win + n) % n], -PI, PI)
		lab[i] = 0 if absf(d) < thr else int(signf(d))
	# 從一段直線開始掃，避免彎道跨過起點被切成兩段
	var i0 := lab.find(0)
	assert(i0 >= 0, "賽道沒有直線段")
	# 填補同方向彎道之間 < 12 m 的短直線
	var gap_max := int(12.0 / ds)
	var k := 0
	while k < n:
		var i := (i0 + k) % n
		if lab[i] != 0:
			var s := lab[i]
			var j := 1
			while j <= gap_max and lab[(i + j) % n] == 0:
				j += 1
			if j > 1 and j <= gap_max and lab[(i + j) % n] == s:
				for g in range(1, j):
					lab[(i + g) % n] = s
		k += 1
	_corner_of.resize(n)
	_corner_of.fill(-1)
	k = 0
	while k < n:
		var i := (i0 + k) % n
		if lab[i] == 0:
			k += 1
			continue
		var s := lab[i]
		var start := i
		var total := 0.0
		var max_turn := 0.0
		var members: Array[int] = []
		while k < n and lab[(i0 + k) % n] == s:
			var a := (i0 + k) % n
			members.append(a)
			total += wrapf(yaws[(a + 1) % n] - yaws[a], -PI, PI)
			var local := absf(wrapf(yaws[(a + win) % n] - yaws[(a - win + n) % n], -PI, PI))
			max_turn = maxf(max_turn, local)
			k += 1
		if absf(rad_to_deg(total)) < 20.0:
			continue
		var idx := corners.size()
		# 收緊：最急處在後半段，而且比入彎處急很多（入彎看起來比實際緩）
		var min_r := (2 * win * ds) / maxf(max_turn, 1e-3)
		var min_at := 0
		for m_i in members.size():
			if radius_at(members[m_i]) <= min_r * 1.05:
				min_at = m_i
				break
		var entry_r := radius_at(members[mini(int(8.0 / ds), members.size() - 1)])
		corners.append({
			"start": start,
			"end": members[-1],
			"dir": 1 if total > 0 else -1,
			"angle_deg": roundi(rad_to_deg(total)),
			"min_radius": roundi(min_r),
			"entry_radius": roundi(minf(entry_r, 999.0)),
			"tightens": min_at > members.size() / 2 and entry_r > min_r * 1.6,
		})
		for a in members:
			_corner_of[a] = idx
	# 由後往前掃兩圈，算出每點「目前或下一個」彎道
	_next_corner.resize(n)
	_next_corner.fill(-1)
	var cur := -1
	for kk in range(2 * n - 1, -1, -1):
		var i := (i0 + kk) % n
		if _corner_of[i] >= 0:
			cur = _corner_of[i]
		_next_corner[i] = cur


func summary() -> String:
	var lines := ["賽道長度 %.0f m，取樣點 %d，彎道 %d 個" % [length, n, corners.size()]]
	for c in corners:
		lines.append("  %s（實際 %d°），起點 %d m，最小半徑 %d m" % [
			PaceNote.from_corner(c).describe(), absi(c["angle_deg"]), roundi(c["start"] * ds), c["min_radius"]])
	return "\n".join(lines)
