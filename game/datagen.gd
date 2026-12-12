class_name DataGen
extends RefCounted
## headless 資料產生：從隨機（或錄下來的）起始狀態出發，套用隨機指令並模擬幾秒，
## 記錄結果狀態。這只是產生訓練資料用的腳本，不是遊戲裡的 AI。
##
## godot --headless --path . -- --datagen --n 2000 --seed 1 --out data/gen.jsonl [--from data/rec_xxx.jsonl]

const DT := 1.0 / 30.0

## 隨機指令的權重（same 的比例高，模擬玩家常常只改其中一項）
const THROTTLE_W := {"same": 35, "up": 15, "down": 12, "full": 7, "coast": 8, "brake": 9, "brake_hard": 7, "reverse": 4}
const STEER_W := {"same": 30, "left": 10, "right": 10, "nudge_left": 5, "nudge_right": 5,
	"hard_left": 6, "hard_right": 6, "center": 18, "flip": 5}
const LEVEL_W := {"R": 3, "B2": 2, "B1": 4, "0": 12, "1": 20, "2": 25, "3": 22, "4": 12}


static func run(opts: Dictionary) -> void:
	var n := int(opts.get("n", 1000))
	var rng := RandomNumberGenerator.new()
	rng.seed = int(opts.get("seed", 1))
	var out := _abs_path(str(opts.get("out", "data/gen.jsonl")))
	var starts: Array = []
	if opts.has("from"):
		starts = _load_poses(_abs_path(str(opts["from"])))
		print("從 %d 筆錄製狀態出發" % starts.size())

	var track := Track.new()
	var car := CarSim.new(track)
	var f := FileAccess.open(out, FileAccess.WRITE)
	assert(f != null, "無法寫入 " + out)
	var t0 := Time.get_ticks_msec()
	var stats := {"bump": 0, "wall_ahead": 0, "reverse": 0, "stopped": 0}
	for k in n:
		_random_start(car, track, rng, starts)
		# 三種情境：剛下完一個指令（50%）、連續幾個指令後（30%）、快撞或剛撞（20%）
		var r := rng.randf()
		var mode := "fresh" if r < 0.5 else ("drift" if r < 0.8 else "danger")
		var cmds := 1 if mode == "fresh" else rng.randi_range(1, 2)
		for j in cmds:
			var t_id: String = _pick(rng, THROTTLE_W)
			var s_id: String = _pick(rng, STEER_W)
			if t_id == "same" and s_id == "same":
				s_id = "center"
			car.apply_command(t_id, s_id)
			_simulate(car, rng.randf_range(0.2, 1.0) if mode == "fresh" else rng.randf_range(0.3, 1.5))
		if mode == "danger":
			_run_into_danger(car)
		var st := StateText.build(car)
		var rec := {
			"src": "gen",
			"mode": mode,
			"id": "g%d_%06d" % [int(opts.get("seed", 1)), k],
			"pose": car.pose(),
			"state": st,
			"text": StateText.render(st, ControlSpec.prev_placeholder()),
		}
		f.store_line(JSON.stringify(rec))
		stats["bump"] += int(st["bump_ago"] >= 0.0)
		stats["wall_ahead"] += int(st["wall_ahead"] >= 0 and st["wall_ahead"] < 25)
		stats["reverse"] += int(st["speed_kmh"] < 0)
		stats["stopped"] += int(st["speed_kmh"] == 0)
	f.close()
	print("產生 %d 筆 → %s（%.1f 秒）" % [n, out, (Time.get_ticks_msec() - t0) / 1000.0])
	print("剛撞牆 %d｜25 m 內會撞牆 %d｜倒退 %d｜停止 %d" % [stats["bump"], stats["wall_ahead"], stats["reverse"], stats["stopped"]])


static func _random_start(car: CarSim, track: Track, rng: RandomNumberGenerator, starts: Array) -> void:
	car.reset_to_start()
	car.time = 100.0  # 讓「剛撞牆」等計時從乾淨狀態開始
	car.last_bump_time = -INF
	if not starts.is_empty() and rng.randf() < 0.7:
		var p: Dictionary = starts[rng.randi() % starts.size()]
		car.set_pose(Vector2(p["x"], p["z"]), p["yaw"], p["speed"])
		car.throttle = p["throttle"]
		car.steer = int(p["steer"])
	else:
		var i := rng.randi() % track.n
		var lim := car.wall_limit()
		var calm := rng.randf() < 0.6  # 60%：方向盤配合彎道、車頭大致對正（像正常在開）
		var lat := rng.randf_range(-lim, lim) * (0.5 if calm else 0.85)
		var herr := rng.randfn(0.0, deg_to_rad(5.0 if calm else 15.0))
		if rng.randf() < 0.1:
			herr = rng.randf_range(-PI, PI)
		var p := track.pts[i] + track.right(i) * lat
		car.set_pose(p, wrapf(track.yaws[i] + herr, -PI, PI), maxf(0.0, rng.randfn(14.0, 8.0)))
		car.throttle = _pick(rng, LEVEL_W)
		car.steer = _steer_for(track.curvature(i)) if calm else clampi(roundi(rng.randfn(0.0, 1.2)), -3, 3)
		if car.throttle == "R":
			car.speed = -rng.randf_range(0.0, 3.0)
	car.steer_k = ControlSpec.steer_curvature(car.steer)
	# 先依起始等級穩定跑一下，讓速度與方向盤角度一致
	_simulate(car, rng.randf_range(0.2, 1.0))
	car.last_cmd = {}


## 最接近賽道曲率的方向等級。
static func _steer_for(k: float) -> int:
	var need := -k  # 賽道 k > 0 是左彎；控制曲率正 = 右
	var best := 0
	for lv in range(-ControlSpec.steer_max(), ControlSpec.steer_max() + 1):
		if absf(ControlSpec.steer_curvature(lv) - need) < absf(ControlSpec.steer_curvature(best) - need):
			best = lv
	return best


static func _simulate(car: CarSim, seconds: float) -> void:
	var t_end := car.time + seconds
	while car.time < t_end:
		car.step(DT)


## 繼續跑到「快撞牆」或「剛撞牆」，最多 4 秒；產生危急狀態的樣本。
static func _run_into_danger(car: CarSim) -> void:
	var t_end := car.time + 4.0
	var check := 0
	while car.time < t_end:
		car.step(DT)
		check += 1
		if car.time - car.last_bump_time < 0.2:
			return
		if check % 6 == 0 and absf(car.speed) > 0.5:
			var y := car.yaw if car.speed > 0 else wrapf(car.yaw + PI, -PI, PI)
			var d := car.track.wall_ahead(car.pos, y, car.idx, 25.0, car.wall_limit())
			if d >= 0.0 and d < 25.0:
				return


static func _pick(rng: RandomNumberGenerator, weights: Dictionary) -> String:
	var total := 0
	for w in weights.values():
		total += int(w)
	var r := rng.randi() % total
	for key in weights:
		r -= int(weights[key])
		if r < 0:
			return key
	return weights.keys()[0]


static func _load_poses(path: String) -> Array:
	var poses := []
	var f := FileAccess.open(path, FileAccess.READ)
	assert(f != null, "無法讀取 " + path)
	while not f.eof_reached():
		var line := f.get_line().strip_edges()
		if line.is_empty():
			continue
		var rec = JSON.parse_string(line)
		if rec is Dictionary and rec.has("pose"):
			poses.append(rec["pose"])
	return poses


## 相對路徑以專案根目錄為準。
static func _abs_path(p: String) -> String:
	if p.is_absolute_path():
		return p
	return ProjectSettings.globalize_path("res://" + p)


## 自我測試：用簡單規則「下指令」繞一圈，確認賽道開得完、計圈正常。
## 規則只透過 apply_command 下指令（跟玩家一樣），每 0.5 秒判斷一次。
static func selftest() -> void:
	var track := Track.new()
	var car := CarSim.new(track)
	var next_t := 0.0
	car.apply_command("up", "same")
	car.apply_command("up", "same")
	while car.lap < 1 and car.time < 300.0:
		if car.time >= next_t:
			next_t += 0.5
			var ahead := (car.idx + 8) % track.n
			var want := _steer_for(track.curvature(ahead))
			# 修正偏離與車頭角度
			var err := car.lateral * 0.15 - rad_to_deg(track.heading_error(car.yaw, car.idx)) * 0.08
			want = clampi(want - roundi(err), -3, 3)
			var s_id := "same"
			if want == 0 and car.steer != 0:
				s_id = "center"
			elif want < car.steer:
				s_id = "left"
			elif want > car.steer:
				s_id = "right"
			var c := track.corner_info(car.idx)
			var slow: bool = not c.is_empty() and absi(c["angle"]) > 60 and c["dist"] < 40
			var t_id := "same"
			if slow and car.throttle != "1":
				t_id = "down"
			elif not slow and car.throttle != "2":
				t_id = "up"
			car.apply_command(t_id, s_id)
		car.step(DT)
	print("自我測試：%s，圈速 %.1f 秒，撞牆 %d 次" % ["完成一圈" if car.lap >= 1 else "沒跑完", car.last_lap, car.bumps])
