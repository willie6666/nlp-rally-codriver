class_name RallyBench
extends RefCounted
## headless 基準測試：同一個車手，給不同品質的路書，各跑一圈。
##   none          不報路，只說出發（下限）
##   oracle        標準路書，含距離，彎前 250 m 內就報（上限）
##   oracle_text   標準路書先轉成文字、再經過解析器（檢查解析器）
##   oracle_nodist 標準路書，不講距離（依序綁到下一個彎）
##   late          彎前 15 m 才喊（來不及煞車）
##   angle_small   角度報小一級（90 → 60）
##   angle_big     角度報大一級（90 → 135）
##   angle_small2  角度報小兩級（90 → 45）
##   angle_big2    角度報大兩級（90 → 180）
##   flip_dir      左右講反
##
## godot --headless --path . -- --bench [--vision 20] [--seed 2 | --classic] [--only 類型 --events]

const DT := 1.0 / 60.0
const LEAD_FAR := 250.0  ## 標準路書：彎前 250 m 內就報
const LEAD_LATE := 15.0  ## 太晚喊

const KINDS := ["none", "oracle", "oracle_text", "oracle_nodist", "late", "angle_small", "angle_big", "angle_small2", "angle_big2", "flip_dir"]


static func run(opts: Dictionary) -> void:
	var vision := float(opts.get("vision", 18.0))
	var tr := make_track(opts)
	print("車手視野 %.0f m｜賽道 %s，%d m，%d 個彎" % [vision, "預設" if opts.has("classic") else "種子 %d" % int(opts.get("seed", 2)), roundi(tr.length), tr.corners.size()])
	print("| 路書 | 圈速 s | 撞車 | 推回 | 最高 km/h | 報對 | 沒報 | 講反 | 角度小 | 角度大 |")
	print("|---|---|---|---|---|---|---|---|---|---|")
	var results := {}
	var kinds: Array = [opts["only"]] if opts.has("only") else KINDS
	for kind in kinds:
		var r := run_one(kind, vision, opts)
		results[kind] = r
		var s: Dictionary = r["stats"]
		print("| %s | %.1f | %d | %d | %d | %d | %d | %d | %d | %d |" % [
			kind, r["lap"], s["crash"], s["reset"], r["vmax"],
			s["matched"], s["unannounced"], s["wrong_dir"], s["angle_small"], s["angle_big"]])
	if opts.has("only"):
		if opts.has("events"):
			for e in results[opts["only"]]["events"]:
				print(JSON.stringify(e))
		print(results[opts["only"]]["end"])
		return
	var lo: float = results["none"]["lap"]
	var hi: float = results["oracle"]["lap"]
	print("\n路書效益分數 =（不報 − 該次）／（不報 − 標準），1 = 跟標準路書一樣好")
	for kind in KINDS:
		print("  %-14s %.2f" % [kind, (lo - results[kind]["lap"]) / maxf(lo - hi, 0.01)])


static func make_track(opts: Dictionary) -> Track:
	if opts.has("classic"):
		return Track.new()
	return Track.generate(int(opts.get("seed", 2)))


static func run_one(kind: String, vision: float, opts := {}) -> Dictionary:
	var track := make_track(opts)
	var car := CarSim.new(track)
	var drv := Driver.new(car)
	drv.vision = vision
	drv.vision = vision
	drv.a_lat_plan = float(opts.get("alat", drv.a_lat_plan))
	drv.a_brake_plan = float(opts.get("abrake", drv.a_brake_plan))
	var vmax := 0.0
	drv.apply(NoteParser.parse("出發"))
	var lead := LEAD_LATE if kind == "late" else LEAD_FAR
	while car.lap < 1 and car.time < 900.0:
		if kind != "none":
			for cid in drv.corners_ahead():
				var d := drv.corner_dist(cid)
				if d > lead or car.progress + d >= track.length:
					break
				if drv.note_for(cid) == null and cid != drv._in_corner:
					_announce(drv, track.corners[cid], d, kind)
		drv.step(DT)
		car.step(DT)
		vmax = maxf(vmax, car.speed)
	return {
		"lap": car.last_lap if car.lap >= 1 else INF,
		"bumps": car.bumps,
		"vmax": roundi(vmax * 3.6),
		"stats": drv.stats.duplicate(),
		"events": drv.events,
		"end": "idx %d speed %.1f recovering %s active_corner %d in_corner %d" % [car.idx, car.speed, drv._recovering, drv.active_corner, drv._in_corner],
	}


static func _announce(drv: Driver, c: Dictionary, d: float, kind: String) -> void:
	var note := PaceNote.from_corner(c)
	note.dist = snappedf(d, 10.0)
	match kind:
		"oracle_nodist":
			note.dist = -1.0
		"angle_small":
			note.angle = PaceNote.step_angle(note.angle, -1)
		"angle_big":
			note.angle = PaceNote.step_angle(note.angle, 1)
		"angle_small2":
			note.angle = PaceNote.step_angle(note.angle, -2)
		"angle_big2":
			note.angle = PaceNote.step_angle(note.angle, 2)
		"flip_dir":
			note.dir = -note.dir
		"oracle_text":
			drv.apply(NoteParser.parse(note.describe()))
			return
	drv.add_note(note)


## 解析器自我測試：印出每句的解析結果。
static func parse_test() -> void:
	var samples := [
		"右90", "一百後 左45 收緊", "右迴轉", "左九十接右四十五", "直線兩百",
		"前面一百五十公尺右邊直角，小心", "左邊緩彎別切", "煞！", "左左左", "往右一點",
		"不是，是左邊", "反了", "再急一點", "慢一點", "衝", "好漂亮", "右60 80後左135",
		"八十後右邊髮夾", "停", "右！", "左45度", "右三十度彎", "左一百三十五",
	]
	for s in samples:
		print("%-24s → %s" % [s, NoteParser.describe(NoteParser.parse(s))])
	# 標準路書轉文字再解析，應該得到同樣的路書
	var track := Track.new()
	var ok := 0
	for c in track.corners:
		var g := PaceNote.from_corner(c)
		g.dist = 90.0
		var got: Array = NoteParser.parse(g.describe())
		var same: bool = got.size() == 1 and got[0]["type"] == "note" and got[0]["note"].describe() == g.describe()
		ok += int(same)
		if not same:
			print("  來回不一致：%s → %s" % [g.describe(), NoteParser.describe(got)])
	print("標準路書來回一致：%d/%d" % [ok, track.corners.size()])
