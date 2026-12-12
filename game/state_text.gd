class_name StateText
extends RefCounted
## 狀態 → 模型看到的文字。這是唯一的實作：遊戲中和訓練資料都用這裡的輸出。

const WALL_AHEAD_MAX := 50.0
const BUMP_RECENT := 3.0


## 擷取結構化狀態（數字已四捨五入，存檔與產生文字都用它）。
static func build(car: CarSim) -> Dictionary:
	var tr := car.track
	var st := {
		"speed_kmh": roundi(car.speed * 3.6),
		"throttle": car.throttle,
		"steer": car.steer,
		"nudge": car.nudge_dir if car.nudge_t > 0.0 else 0,
		"corner": tr.corner_info(car.idx),
		"wall_left": snappedf(tr.wall_offset + car.lateral - CarSim.HALF_WIDTH, 0.1),
		"wall_right": snappedf(tr.wall_offset - car.lateral - CarSim.HALF_WIDTH, 0.1),
		"heading_deg": roundi(rad_to_deg(tr.heading_error(car.yaw, car.idx))),
		"wall_ahead": -1,
		"bump_ago": -1.0,
		"last": {},
	}
	if car.speed > 0.5:
		var d := tr.wall_ahead(car.pos, car.yaw, car.idx, WALL_AHEAD_MAX, car.wall_limit())
		st["wall_ahead"] = roundi(d) if d >= 0.0 else -1
	elif car.speed < -0.5:
		var d := tr.wall_ahead(car.pos, wrapf(car.yaw + PI, -PI, PI), car.idx, WALL_AHEAD_MAX, car.wall_limit())
		st["wall_ahead"] = roundi(d) if d >= 0.0 else -1
	var ago := car.time - car.last_bump_time
	if ago <= BUMP_RECENT:
		st["bump_ago"] = snappedf(ago, 0.1)
	if not car.last_cmd.is_empty():
		st["last"] = {
			"throttle": car.last_cmd["throttle"],
			"steer": car.last_cmd["steer"],
			"age": snappedf(car.time - car.last_cmd["time"], 0.1),
		}
	return st


## prev：上一句玩家說的話。資料產生時傳入 ControlSpec.prev_placeholder()。
static func render(st: Dictionary, prev: String) -> String:
	var lines: Array[String] = []

	var v: int = st["speed_kmh"]
	var speed_txt := "停止" if v == 0 else ("倒退 %d km/h" % -v if v < 0 else "%d km/h" % v)
	var th: String = st["throttle"]
	var th_txt: String = ControlSpec.throttle_level(th)["zh"]
	if th in ["1", "2", "3", "4"]:
		th_txt += "（%s/4）" % th
	var s: int = st["steer"]
	var smax := ControlSpec.steer_max()
	var steer_txt := "正" if s == 0 else ("%s %d/%d" % ["左" if s < 0 else "右", absi(s), smax])
	if st["nudge"] != 0:
		steer_txt += "，正短暫偏%s" % ("左" if st["nudge"] < 0 else "右")
	lines.append("速度 %s｜油門 %s｜方向 %s" % [speed_txt, th_txt, steer_txt])

	var last: Dictionary = st["last"]
	if last.is_empty():
		lines.append("上一個指令：無")
	else:
		lines.append("上一個指令：「%s」（%.1f 秒前）" % [prev, last["age"]])

	var c: Dictionary = st["corner"]
	if c.is_empty():
		lines.append("前方：直線")
	else:
		var side := "左" if c["dir"] > 0 else "右"
		var kind := "%s%s（約 %d°）" % [side, Track.severity(c["angle"]), absi(c["angle"])]
		if c["inside"]:
			lines.append("正在過%s，%d m 後出彎" % [kind, c["dist"]])
		else:
			lines.append("前方 %d m：%s" % [c["dist"], kind])

	var h: int = st["heading_deg"]
	var head_txt: String
	if absi(h) > 100:
		head_txt = "車頭朝反方向（逆向）"
	elif absi(h) < 5:
		head_txt = "車頭對正賽道"
	else:
		head_txt = "車頭偏%s %d°" % ["左" if h > 0 else "右", absi(h)]
	lines.append("左牆 %.1f m｜右牆 %.1f m｜%s" % [st["wall_left"], st["wall_right"], head_txt])

	if st["wall_ahead"] >= 0:
		var where := "照目前方向" if v >= 0 else "照目前倒車方向"
		lines.append("%s，%d m 後撞牆" % [where, st["wall_ahead"]])
	if st["bump_ago"] >= 0.0:
		lines.append("剛撞到牆（%.1f 秒前）" % st["bump_ago"])
	return "\n".join(lines)
