extends SceneTree
## 模擬玩家：車子在彎道入口、某個速度，馬上說「向左／向右」，車頭對準出彎方向時說「好」。看每個彎過不過得去。
func _initialize() -> void:
	## 用法：godot --headless --path . --script res://game/turn_test.gd
	if OS.get_environment("STEER_BRAKE"):  # 試參數用
		Driver.STEER_BRAKE = float(OS.get_environment("STEER_BRAKE"))
	for v in [50.0, 80.0, 110.0, 130.0]:
		_all(v)
	quit()


func _all(kmh: float) -> void:
	var tr := Track.generate(2)
	var ok := 0
	var tot := 0
	var res := []
	for c in tr.corners:
		if absi(c["angle_deg"]) < 60:
			continue
		tot += 1
		var w := RaceWorld.new(tr, 0)
		var d := w.driver
		var car := w.car
		var i0: int = c["start"]
		car.set_pose(tr.pts[i0], tr.yaws[i0], kmh / 3.6)
		d.reset()
		d.apply([{"type": "cmd", "cmd": "go"}])
		var n := PaceNote.new()
		n.kind = "corner"; n.dir = c["dir"]; n.angle = 90; n.angle_given = false; n.dist = 0.0
		d.apply([{"type": "note", "note": n}])
		var done := false
		var bumps0 := car.bumps
		var exit_yaw: float = tr.yaws[c["end"]]
		var grass := 0
		for k in 60 * 15:
			w.step(1.0 / 60.0)
			grass += int(car.on_grass)
			if not done and absf(wrapf(car.yaw - exit_yaw, -PI, PI)) < deg_to_rad(8):
				d.apply([{"type": "fix", "fix": "straighten"}])
				done = true
			var past := wrapi(car.idx - c["end"], 0, tr.n)
			if past < tr.n / 2 and past * tr.ds > 20.0:
				break
		var good := car.bumps == bumps0 and done
		ok += int(good)
		res.append("%s%d°/R%d:%s" % ["左" if c["dir"] > 0 else "右", absi(c["angle_deg"]), c["min_radius"], "過" if good and grass < 20 else ("草" if good else ("撞" if car.bumps > bumps0 else "沒轉到"))])
	print("進彎 %d km/h：過了 %d / %d  " % [kmh, ok, tot], " ".join(res))
