extends SceneTree
## 重播遊戲紀錄（data/rally_*.jsonl）：同一條賽道、同一個時間送同樣的指令，印出車手的反應和狀態。
## LOG=data/rally_XXX.jsonl NAI=3 TSTART=10 TEND=20 godot --headless --path . --script res://game/replay_log.gd
## （TSTART 之後每 0.25 秒印一次車子和指令狀態；車手的程式改過之後，後面會和原本那局越差越遠）
func _initialize() -> void:
	var path := OS.get_environment("LOG")
	var f := FileAccess.open("res://" + path, FileAccess.READ)
	var evs := []
	var seed := 2
	while not f.eof_reached():
		var l := f.get_line()
		if l.is_empty():
			continue
		var r: Dictionary = JSON.parse_string(l)
		if r.get("kind") == "start":
			seed = int(r["track_seed"])
		if r.has("actions"):
			# 動作是模型回覆後才生效：新紀錄有 t_apply；舊紀錄用 說完的時間 + 模型來回時間
			var ta := float(r.get("t_apply", float(r["context"]["t"]) + float(r.get("nlu", {}).get("ms", 0)) / 1000.0))
			evs.append([ta, r["actions"], r["text"], r["context"]])
	if OS.get_environment("STEER_LAT"):  # 試參數用：不改程式就能重播看看
		Driver.STEER_LAT = float(OS.get_environment("STEER_LAT"))
	if OS.get_environment("STEER_BRAKE"):
		Driver.STEER_BRAKE = float(OS.get_environment("STEER_BRAKE"))
	var tr := Track.generate(seed)
	var w := RaceWorld.new(tr, int(OS.get_environment("NAI")))
	var d := w.driver
	var car := w.car
	d.reset()
	if OS.get_environment("VTOP"):  # 試：限制最高速（km/h）
		d.v_top = float(OS.get_environment("VTOP")) / 3.6
	var ei := 0
	var t_end := float(OS.get_environment("TEND"))
	while car.time < t_end:
		while ei < evs.size() and car.time >= evs[ei][0]:
			var acts := []
			for a in evs[ei][1]:
				var b: Dictionary = a.duplicate(true)
				if b["type"] == "note":
					b["note"] = PaceNote.from_dict(b["note"])
				acts.append(b)
			var c: Dictionary = evs[ei][3]
			print("t=%.2f 說「%s」（紀錄：%s km/h 側 %s 車頭差 %s｜重播：%.0f km/h 側 %.1f 車頭差 %.0f）→ %s" % [car.time, evs[ei][2], c["speed_kmh"], c["lateral"], c["heading_err"], car.speed * 3.6, car.lateral, rad_to_deg(wrapf(car.yaw - tr.yaws[car.idx], -PI, PI)), "…"])
			d.apply(acts)
			print("      車手：", d.speech)
			ei += 1
		var k := roundi(car.time * 60.0)
		if k % int(OS.get_environment("EVERY") if OS.get_environment("EVERY") else "15") == 0 and car.time > float(OS.get_environment("TSTART")):
			var q := []
			for m in d.maneuvers:
				q.append("%s%s s0%+.0f len%.0f R%.0f goal%s" % [m["kind"], "L" if m["dir"] > 0 else "R", m["s0"] - d.s_car, m["len"], m.get("radius", 0), ("%.0f" % rad_to_deg(wrapf(m["yaw_goal"] - car.yaw, -PI, PI))) if m.has("yaw_goal") else "-"])
			print("   %.2fs %3.0fkm/h 側%+.1f 車頭差%+.0f 航向%+.1f 牆%s 撞%d v目標%.0f steer%+.2f brk%.2f settle%s %s" % [car.time, car.speed * 3.6, car.lateral, rad_to_deg(wrapf(car.yaw - tr.yaws[car.idx], -PI, PI)), rad_to_deg(car.yaw), car.touching_wall, car.bumps, d.dbg.get("v_plan", 0) * 3.6, car.cmd_steer, car.cmd_brake, d._settle, q])
		w.step(1.0 / 60.0)
	print("結束：撞牆 %d 次" % car.bumps)
	quit()
