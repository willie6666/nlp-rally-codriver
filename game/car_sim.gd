class_name CarSim
extends RefCounted
## 車輛模擬（純計算，不含畫面，可在 headless 下快速跑）。
## 玩家指令只改兩個「持續的控制等級」：油門 throttle 與方向 steer。
## 直接操控模式沒有任何自動駕駛：指令沒改，車就一直照原本的等級開。
## auto_drive = true 時改用卡丁車物理（自行車模型 + 輪胎滑移 + 摩擦圓），
## 由車手 AI（driver.gd）踩油門、煞車、轉方向盤；過快會推頭或甩尾，草地抓地力只有一半。

const WHEELBASE := 2.6
const HALF_WIDTH := 1.0
const ACCEL := 5.0  ## 低速時的最大加速度 m/s²
const ENGINE_BRAKE := 2.0  ## 速度高於目標時的減速
const COAST_DECEL := 1.2  ## 滑行
const BRAKE := 6.0
const BRAKE_HARD := 12.0
const REV_ACCEL := 3.0
const LAT_LIMIT := 9.0  ## 輪胎側向抓地上限 m/s²，超過就推頭
const STEER_RATE := 0.08  ## 曲率變化速度（1/m 每秒），模擬方向盤轉動需要時間
const BUMP_SPEED := 1.5  ## 撞牆時法向速度超過此值才算一次撞擊

# ---- 卡丁車物理（auto_drive）----
const K_MASS := 200.0
const K_A := 0.9  ## 重心到前軸（m）；重心偏後，後輪負重多（後驅比較有力）
const K_B := 0.7  ## 重心到後軸
const K_IZ := 110.0  ## 轉動慣量
const MU := 1.8  ## 路面抓地（約 1.8 g，賽車光頭胎）；前輪略低 → 極限時推頭（比較好救）
const MU_FRONT := 0.95  ## 前輪抓地 = MU × 0.95
const MU_GRASS := 0.8
const TIRE_BF := 8.0  ## 簡化魔術公式 F = D·sin(C·atan(B·α))；後輪較硬 → 轉向不足
const TIRE_BR := 11.0
const TIRE_C := 1.4
const TRACTION := 0.85  ## 循跡控制：驅動力最多用掉後輪 85% 抓地
const POWER := 550.0  ## 每公斤功率 W/kg
const DRIVE_MAX := 14.0  ## 低速最大加速度
const DRAG := 0.0015  ## 空氣阻力係數（極速約 70 m/s ≈ 250 km/h）
const ROLL := 0.3
const GRASS_DRAG := 0.18  ## 草地額外減速（每 m/s 速度，m/s²）
const WALL_SCRAPE := 8.0  ## 貼著牆時的額外減速
const STEER_MAX := 0.5  ## 前輪最大角度（rad）
const STEER_SPEED := 4.0  ## 方向盤轉速（rad/s）
const SUBSTEPS := 6

const THROTTLE_ORDER := ["R", "B2", "B1", "0", "1", "2", "3", "4"]

var track: Track
var pos := Vector2.ZERO
var yaw := 0.0
var speed := 0.0  ## m/s，負數為倒退
var throttle := "0"
var steer := 0  ## -max..max，負 = 左
var steer_k := 0.0  ## 目前實際曲率（1/m），正 = 右
var nudge_dir := 0
var nudge_t := 0.0
var idx := 0
var lateral := 0.0
var time := 0.0

## 車手 AI 模式（卡丁車物理）
var auto_drive := false
var cmd_steer := 0.0  ## 想要的前輪角度 rad（正 = 左）
var cmd_throttle := 0.0  ## 0..1
var cmd_brake := 0.0  ## 0..1
var vel := Vector2.ZERO  ## 世界座標速度
var yaw_rate := 0.0  ## rad/s（正 = 往左轉）
var delta_f := 0.0  ## 目前前輪角度 rad（正 = 左）
var on_grass := false
var slip := 0.0  ## 後輪滑移角（甩尾程度，畫面／除錯用）
var touching_wall := false
var _fyr_last := 0.0  ## 上一步後輪側向力（循跡控制用）
var last_impact := 0.0  ## 最近一次撞牆的法向速度 m/s（撞得越正越大）

## 最近一次有效指令：{throttle, steer, text, time}
var last_cmd: Dictionary = {}
var last_bump_time := -INF
var bumps := 0

## 計圈
var lap := 0
var lap_running := false
var lap_start := 0.0
var progress := 0.0
var last_lap := INF
var best_lap := INF


func _init(t: Track) -> void:
	track = t
	reset_to_start()


func reset_to_start() -> void:
	set_pose(track.pts[0], track.yaws[0], 0.0)
	throttle = "0"
	steer = 0
	steer_k = 0.0
	nudge_dir = 0
	nudge_t = 0.0
	last_cmd = {}
	last_bump_time = -INF
	bumps = 0
	lap = 0
	lap_running = false
	progress = 0.0


func set_pose(p: Vector2, y: float, v: float) -> void:
	pos = p
	yaw = y
	speed = v
	vel = forward() * v
	yaw_rate = 0.0
	delta_f = 0.0
	idx = track.project(pos)
	lateral = track.lateral(pos, idx)


## 畫面用的前輪角度（rad），正 = 右。
func wheel_angle() -> float:
	if auto_drive:
		return -delta_f
	return atan(WHEELBASE * steer_k)


func left() -> Vector2:
	var f := forward()
	return Vector2(f.y, -f.x)


func forward() -> Vector2:
	return Vector2(-sin(yaw), -cos(yaw))


func wall_limit() -> float:
	return track.wall_offset - HALF_WIDTH


func effective_steer() -> int:
	if nudge_t > 0.0:
		return clampi(steer + nudge_dir, -ControlSpec.steer_max(), ControlSpec.steer_max())
	return steer


static func target_ms(level: String) -> float:
	return float(ControlSpec.throttle_level(level).get("target_kmh", 0.0)) / 3.6


## 套用一個指令。t_id / s_id 是 control_spec.json 裡的選項 id。
## 回傳 {changed, unclear}。
func apply_command(t_id: String, s_id: String, text := "") -> Dictionary:
	var before := [throttle, steer]
	var smax := ControlSpec.steer_max()
	match t_id:
		"full":
			throttle = "4"
		"up":
			if throttle in ["R", "B2", "B1", "0"]:
				throttle = "1"
			else:
				throttle = str(mini(int(throttle) + 1, 4))
		"down":
			match throttle:
				"R", "0":
					throttle = "B1"
				"1":
					throttle = "0"
				"2", "3", "4":
					throttle = str(int(throttle) - 1)
		"coast":
			throttle = "0"
		"brake":
			throttle = "B1"
		"brake_hard":
			throttle = "B2"
		"reverse":
			throttle = "R"
	match s_id:
		"nudge_left":
			nudge_dir = -1
			nudge_t = ControlSpec.nudge_seconds()
		"nudge_right":
			nudge_dir = 1
			nudge_t = ControlSpec.nudge_seconds()
		"left":
			steer = maxi(steer - 1, -smax)
		"right":
			steer = mini(steer + 1, smax)
		"hard_left":
			steer = -smax
		"hard_right":
			steer = smax
		"center":
			steer = 0
		"flip":
			steer = -steer
	var unclear := t_id == "unclear" or s_id == "unclear"
	var acted := not (t_id in ["same", "unclear"] and s_id in ["same", "unclear"])
	if acted:
		last_cmd = {"throttle": t_id, "steer": s_id, "text": text, "time": time}
	return {"changed": before != [throttle, steer] or s_id.begins_with("nudge"), "unclear": unclear}


func step(dt: float) -> void:
	time += dt
	if auto_drive:
		var old_idx := idx
		var h := dt / SUBSTEPS
		for k in SUBSTEPS:
			_kart_substep(h)
		_after_move(old_idx, dt)
		return
	_step_levels(dt)
	_step_motion(dt)


## 卡丁車：動態自行車模型。車身座標 x 向前、y 向左。
func _kart_substep(h: float) -> void:
	var f := forward()
	var lf := left()
	var vx := vel.dot(f)
	var vy := vel.dot(lf)
	var r := yaw_rate
	delta_f = move_toward(delta_f, clampf(cmd_steer, -STEER_MAX, STEER_MAX), STEER_SPEED * h)
	var g := 9.81
	var mu := MU_GRASS if on_grass else MU
	var ll := K_A + K_B
	var df := mu * MU_FRONT * K_MASS * g * K_B / ll  # 前輪最大摩擦力
	var dr := mu * K_MASS * g * K_A / ll
	# 縱向：後輪驅動；煞車前 6 後 4
	var drive := 0.0
	if cmd_throttle > 0.0 and vx > -0.5:
		drive = K_MASS * minf(DRIVE_MAX, POWER / maxf(vx, 1.0)) * clampf(cmd_throttle, 0.0, 1.0)
	var brake := clampf(cmd_brake, 0.0, 1.0) * mu * K_MASS * g * 0.95
	var sgn := signf(vx) if absf(vx) > 0.05 else 0.0
	var fxf := clampf(-sgn * brake * 0.6, -df * 0.98, df * 0.98)
	# 循跡控制：後輪側向已用掉的抓地，驅動力只能用剩下的
	var tc := minf(dr * TRACTION, sqrt(maxf(0.8 * 0.8 * dr * dr - _fyr_last * _fyr_last, 0.0)))
	var fxr := clampf(drive - sgn * brake * 0.4, -dr * 0.98, tc)
	# 橫向：輪胎滑移角 → 側向力（摩擦圓：縱向用掉的抓地力，橫向就少了）
	var u := maxf(absf(vx), 1.0)
	var af := delta_f - atan2(vy + K_A * r, u)
	var ar := -atan2(vy - K_B * r, u)
	var fyf := sqrt(maxf(df * df - fxf * fxf, 0.0)) * sin(TIRE_C * atan(TIRE_BF * af))
	var fyr := sqrt(maxf(dr * dr - fxr * fxr, 0.0)) * sin(TIRE_C * atan(TIRE_BR * ar))
	slip = absf(ar)
	_fyr_last = fyr
	var cd := cos(delta_f)
	var sd := sin(delta_f)
	var resist := DRAG * vx * absf(vx) + sgn * ROLL + vx * (GRASS_DRAG if on_grass else 0.0) + sgn * (WALL_SCRAPE if touching_wall else 0.0)
	var ax := (fxf * cd - fyf * sd + fxr) / K_MASS - resist
	var ay := (fxf * sd + fyf * cd + fyr) / K_MASS
	var rd := (K_A * (fyf * cd + fxf * sd) - K_B * fyr) / K_IZ
	var vx2 := vx + (ax + vy * r) * h
	if sgn != 0.0 and signf(vx2) != sgn and drive == 0.0:
		vx2 = 0.0  # 煞車／阻力不會讓車倒退
	vy += (ay - vx * r) * h
	r += rd * h
	vx = vx2
	# 低速改用運動學模型（輪胎模型在低速會發散）
	var w := clampf((absf(vx) - 2.0) / 3.0, 0.0, 1.0)
	if w < 1.0:
		var r_kin := vx * tan(delta_f) / ll
		r = lerpf(r_kin, r, w)
		vy = lerpf(K_B * r_kin, vy, w)
	yaw_rate = r
	yaw = wrapf(yaw + r * h, -PI, PI)
	vel = f * vx + lf * vy
	pos += vel * h
	speed = vx


## 卡丁車：投影、草地、撞牆、計圈。
func _after_move(old_idx: int, dt: float) -> void:
	idx = track.project(pos, idx)
	lateral = track.lateral(pos, idx)
	on_grass = track.is_grass(idx, lateral)
	var side := signf(lateral)
	var lim := track.wall_at(idx, side) - HALF_WIDTH
	touching_wall = false
	if absf(lateral) > lim:
		touching_wall = true
		var out := track.right(idx) * side
		pos -= out * (absf(lateral) - lim)
		lateral = lim * side
		var vn := vel.dot(out)
		if vn > 0.0:
			vel -= out * vn * 1.25  # 反彈一點
			vel *= 1.0 - clampf(0.15 + vn / 15.0, 0.0, 0.75)
			yaw_rate *= 0.3
			if vn > BUMP_SPEED and time - last_bump_time > 0.5:
				bumps += 1
				last_bump_time = time
				last_impact = vn
			if vel.length() > 1.0:
				yaw = lerp_angle(yaw, atan2(-vel.x, -vel.y), 0.4)
		speed = vel.dot(forward())
	_count_lap(old_idx)


## 直接操控：依油門／方向等級更新速度與曲率。
func _step_levels(dt: float) -> void:
	# 方向盤
	var eff := effective_steer()
	if nudge_t > 0.0:
		nudge_t -= dt
		if nudge_t <= 0.0:
			nudge_dir = 0
	steer_k = move_toward(steer_k, ControlSpec.steer_curvature(eff), STEER_RATE * dt)

	# 油門／煞車
	match throttle:
		"B1", "B2":
			speed = move_toward(speed, 0.0, (BRAKE if throttle == "B1" else BRAKE_HARD) * dt)
			if absf(speed) < 0.05:
				speed = 0.0
				throttle = "0"
		"0":
			speed = move_toward(speed, 0.0, COAST_DECEL * dt)
		"R":
			if speed > 0.05:
				speed = move_toward(speed, 0.0, BRAKE * dt)
			else:
				speed = move_toward(speed, target_ms("R"), REV_ACCEL * dt)
		_:
			var tgt := target_ms(throttle)
			if speed < -0.05:
				speed = move_toward(speed, 0.0, BRAKE * dt)
			elif speed < tgt:
				speed = minf(tgt, speed + ACCEL * clampf(1.0 - speed / 35.0, 0.35, 1.0) * dt)
			else:
				speed = move_toward(speed, tgt, ENGINE_BRAKE * dt)


## 共用：轉向（受側向抓地上限限制）、移動、撞牆、計圈。
func _step_motion(dt: float) -> void:
	var yaw_rate := -speed * steer_k
	var lat_acc := absf(speed * yaw_rate)
	if lat_acc > LAT_LIMIT:
		yaw_rate *= LAT_LIMIT / lat_acc
		speed = move_toward(speed, 0.0, 1.5 * dt)  # 推頭時輪胎摩擦損失
	yaw = wrapf(yaw + yaw_rate * dt, -PI, PI)
	pos += forward() * speed * dt

	# 賽道投影與撞牆
	var old_idx := idx
	idx = track.project(pos, idx)
	lateral = track.lateral(pos, idx)
	var lim := track.wall_at(idx, signf(lateral)) - HALF_WIDTH
	if absf(lateral) > lim:
		var out := track.right(idx) * signf(lateral)
		pos -= out * (absf(lateral) - lim)
		lateral = lim * signf(lateral)
		var vel := forward() * speed
		var vn := vel.dot(out)
		if vn > 0.0:
			vel -= out * vn
			vel *= 1.0 - clampf(vn / 12.0, 0.0, 0.6)
			if vn > BUMP_SPEED and time - last_bump_time > 0.5:
				bumps += 1
				last_bump_time = time
			if vel.length() > 0.5:
				var vyaw := atan2(-vel.x, -vel.y)
				if speed < 0.0:
					vyaw = wrapf(vyaw + PI, -PI, PI)
				yaw = lerp_angle(yaw, vyaw, 0.5)
			speed = vel.length() * signf(speed)

	_count_lap(old_idx)


## 計圈：沿賽道的前進距離累計滿一圈
func _count_lap(old_idx: int) -> void:
	var n := track.n
	var d_idx := wrapi(idx - old_idx + n / 2, 0, n) - n / 2
	if lap_running:
		progress += d_idx * track.ds
		if progress >= track.length:
			progress -= track.length
			last_lap = time - lap_start
			best_lap = minf(best_lap, last_lap)
			lap += 1
			lap_start = time
	elif speed > 0.5:
		lap_running = true
		lap_start = time
		progress = 0.0


func lap_time() -> float:
	return time - lap_start if lap_running else 0.0


## 存成可還原的姿態（資料產生用）。
func pose() -> Dictionary:
	return {
		"x": snappedf(pos.x, 0.01), "z": snappedf(pos.y, 0.01),
		"yaw": snappedf(yaw, 0.0001), "speed": snappedf(speed, 0.01),
		"throttle": throttle, "steer": steer,
	}
