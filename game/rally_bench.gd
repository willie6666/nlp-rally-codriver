class_name RallyBench
extends RefCounted
## headless 基準測試：自動領航員（Navigator）用不同品質的指令跑一圈。
##   oracle       最好的指令（看賽道算出開始距離和角度）
##   late／early  開始點晚／早 15 m
##   angle_small  角度 ×0.67
##   angle_big    角度 ×1.5
##   flip         左右講反
##   none         只說出發（直直開去撞牆）
## 指令都先轉成文字、再經過解析器（順便測解析器）。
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
			w.driver.apply(NoteParser.parse(say))
		w.step(DT)
		vmax = maxf(vmax, w.car.speed)
	return {"lap": w.car.last_lap if w.car.lap >= 1 else INF, "stats": w.driver.stats,
		"vmax": roundi(vmax * 3.6), "events": w.driver.events}


## 規則解析器批次解析（給 nlu/eval.py 比較用）：一行一句 → 一行 JSON（actions，和 nlu 同格式）。
static func parse_file(inp: String, outp: String) -> void:
	var f := FileAccess.open(inp, FileAccess.READ)
	var o := FileAccess.open(outp, FileAccess.WRITE)
	while not f.eof_reached():
		var line := f.get_line()
		if line.strip_edges().is_empty():
			continue
		var cols := line.split("\t")
		var acts := []
		for a in NoteParser.parse_with_question(cols[0], cols[1] if cols.size() > 1 else ""):
			var d: Dictionary = a.duplicate()
			if d.has("note"):
				d["note"] = d["note"].to_dict()
			acts.append(d)
		o.store_line(JSON.stringify({"text": cols[0], "actions": acts}))
	o.close()


## 解析器自我測試：印出每句的解析結果。
static func parse_test() -> void:
	var samples := [
		"出發", "100後右90", "一百後 左45 收緊", "右90", "現在右90", "50後右迴轉", "100後左九十接右四十五",
		"80後右60 50後左135", "前面一百五十公尺右邊直角，小心", "靠左", "靠右2公尺", "50後靠左一點",
		"往右一點", "左左左", "從左超車", "右邊超過去", "超車", "右邊超急", "早一點", "晚一點", "反了",
		"轉多一點", "不是", "煞！", "慢一點", "停", "好漂亮", "30後右10", "直線兩百", "改成右40", "現在改直走",
	]
	for s in samples:
		print("%-24s → %s" % [s, NoteParser.describe(NoteParser.parse(s))])
