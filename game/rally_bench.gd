class_name RallyBench
extends RefCounted
## headless 基準測試：自動領航員（Navigator）用不同品質的指令跑一圈。
##   oracle       最好的指令（看賽道算出開始距離和角度）
##   late／early  開始點晚／早 15 m
##   angle_small  角度 ×0.67
##   angle_big    角度 ×1.5
##   flip         左右講反
##   none         只說出發（直直開去撞牆）
##
## godot --headless --path . -- --bench [--seed 2 | --classic] [--ai 0] [--only 類型 --events]

const DT := 1.0 / 60.0
const KINDS := ["oracle", "late", "early", "angle_small", "angle_big", "flip", "none"]
const TIME_CAP := 400.0


static func run(opts: Dictionary) -> void:
	var tr := make_track(opts)
	print("賽道 %s，%d m，%d 個彎｜AI 車 %d 台" % ["預設" if opts.has("classic") else "種子 %d" % int(opts.get("seed", 2)),
		roundi(tr.length), tr.corners.size(), int(opts.get("ai", 0))])
	print("| 指令 | 圈速 s | 撞牆 | 撞車 | 指令數 | 最高 km/h |")
	print("|---|---|---|---|---|---|")
	var kinds: Array = [opts["only"]] if opts.has("only") else KINDS
	for kind in kinds:
		var r := run_one(tr, kind, int(opts.get("ai", 0)))
		var s: Dictionary = r["stats"]
		print("| %s | %s | %d | %d | %d | %d |" % [kind, "%.1f" % r["lap"] if r["lap"] < TIME_CAP else "未完成",
			s["crash"], s["car_hit"], s["notes"], r["vmax"]])
		if opts.has("events"):
			for e in r["events"]:
				print(JSON.stringify(e))


static func make_track(opts: Dictionary) -> Track:
	if opts.has("classic"):
		return Track.new()
	return Track.generate(int(opts.get("seed", 2)))


static func run_one(track: Track, kind: String, n_ai := 0) -> Dictionary:
	var w := RaceWorld.new(track, n_ai)
	var nav := Navigator.new(w, kind)
	var vmax := 0.0
	while w.car.lap < 1 and w.car.time < TIME_CAP:
		var say := nav.tick()
		if not say.is_empty():
			w.driver.apply(say["actions"])
		w.step(DT)
		vmax = maxf(vmax, w.car.speed)
	return {"lap": w.car.last_lap if w.car.lap >= 1 else INF, "stats": w.driver.stats,
		"vmax": roundi(vmax * 3.6), "events": w.driver.events}
