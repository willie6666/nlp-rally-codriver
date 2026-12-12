extends "res://game/main.gd"
## 拉力領航模式（主場景）：玩家是領航員，看得到整張地圖；車手不認得路，
## 只照玩家報的路書開。路書先用打字輸入、規則解析（NoteParser），之後換成模型。
##
## 命令列（放在 -- 之後）：
##   --seed 2 | --classic  隨機賽道的種子（預設 2）／改用原本的手工賽道
##   --demo                開場就開啟示範模式（自動報標準路書）
##   --at 560              從賽道 560 m 處出發
##   --say "右三"          開場先送一句
##   --screenshot out.png [--frames 300] [--events]（結束時印出車手事件）
## 其他（--bench、--parsetest、--datagen …）沿用 main.gd。

const CLI_MODES := ["datagen", "selftest", "trackinfo", "bench", "parsetest"]
const SPEECH_SECONDS := 3.5
const PREDICT_SECONDS := 5.0
const PREDICT_EVERY := 0.15

static var next_seed := -1  ## F5 換賽道時，重新載入場景前先記下新種子

var driver: Driver
var minimap: Minimap
var path_mesh := ImmediateMesh.new()
var crash_marker: MeshInstance3D
var _predict_timer := 0.0
var _predicted_crash := false
var track_seed := 2

var notes_label: Label
var speech_label: Label
var parse_label: Label
var input_box: LineEdit
var show_debug := false

var demo := false
var _order: Array = []

var _log_file: FileAccess
var _laps_logged := 0


func _ready() -> void:
	var args := _parse_args(OS.get_cmdline_user_args())
	for m in CLI_MODES:
		if args.has(m):
			super()
			return
	if args.has("classic"):
		track = Track.new()
		track_seed = -1
	else:
		track_seed = next_seed if next_seed >= 0 else int(args.get("seed", 2))
		track = Track.generate(track_seed)
	car = CarSim.new(track)
	driver = Driver.new(car)
	driver.reset()
	_order = range(track.corners.size())
	_order.sort_custom(func(a, b): return track.corners[a]["start"] < track.corners[b]["start"])

	_build_world()
	_build_car()
	_build_path_preview()
	_build_rally_hud()
	cam_yaw = car.yaw
	if args.has("at"):
		var i := int(float(args["at"]) / track.ds) % track.n
		car.set_pose(track.pts[i], track.yaws[i], 0.0)
		driver.reset()
		cam_yaw = car.yaw
	if args.has("demo"):
		demo = true
	if args.has("say"):
		_submit(str(args["say"]))
	if args.has("screenshot"):
		_screenshot(str(args["screenshot"]), int(args.get("frames", 300)))
	else:
		_open_log()


func _physics_process(delta: float) -> void:
	if driver == null:
		return
	if demo:
		_demo_tick()
	driver.step(delta)
	car.step(delta)
	if car.lap > _laps_logged:
		_laps_logged = car.lap
		_write_log({"kind": "lap", "lap": car.lap, "time": snappedf(car.last_lap, 0.01),
			"bumps": car.bumps, "stats": driver.stats.duplicate()})


func _process(delta: float) -> void:
	if driver == null:
		return
	super(delta)
	_predict_timer -= delta
	if _predict_timer <= 0.0:
		_predict_timer = PREDICT_EVERY
		_update_path_preview()
	minimap.queue_redraw()


func _input(event: InputEvent) -> void:
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	match event.keycode:
		KEY_F1:
			demo = not demo
		KEY_F2:
			car.reset_to_start()
			driver.reset()
			_laps_logged = 0
		KEY_F3:
			show_debug = not show_debug
		KEY_F4:
			chase_cam = not chase_cam
		KEY_F5:
			next_seed = randi() % 100000
			get_tree().reload_current_scene()
		KEY_ESCAPE:
			get_tree().quit()
		_:
			return
	get_viewport().set_input_as_handled()


func _unhandled_input(_event: InputEvent) -> void:
	pass  # 直接操控的鍵盤指令在拉力模式不用


# ---------- 輸入 ----------

func _submit(text: String) -> void:
	text = text.strip_edges()
	if text.is_empty():
		return
	var actions := NoteParser.parse(text)
	driver.apply(actions)
	parse_label.text = "「%s」→ %s" % [text, NoteParser.describe(actions)]
	_write_log({"kind": "input", "text": text, "actions": actions.map(driver._action_dict),
		"context": _gold_context()})


func _on_input_submitted(text: String) -> void:
	_submit(text)
	input_box.clear()


## 研究用：說這句話當下，前方兩個彎的標準路書與距離（之後拿來當標註）。
func _gold_context() -> Dictionary:
	var ahead := []
	var ci := track.corner_info(car.idx)
	if not ci.is_empty():
		var k := _order.find(ci["id"])
		for j in 3:
			var cid: int = _order[(k + j) % _order.size()]
			var c: Dictionary = track.corners[cid]
			if j == 0 and ci["inside"]:
				continue
			var g := PaceNote.from_corner(c)
			g.dist = roundf(track.dist_along(car.idx, c["start"]))
			ahead.append(g.to_dict())
			if ahead.size() >= 2:
				break
	return {
		"t": snappedf(car.time, 0.01), "odo": roundi(driver.odo), "speed_kmh": roundi(car.speed * 3.6),
		"queue": driver.notes.map(func(n): return n.to_dict().merged({"corner": n.corner, "corner_dist": roundi(driver.corner_dist(n.corner))})),
		"active": driver.active.to_dict() if driver.active != null else {},
		"gold_ahead": ahead,
	}


# ---------- 示範模式：自動報標準路書 ----------

func _demo_tick() -> void:
	if not driver.started:
		_submit("出發")
	for cid in driver.corners_ahead():
		var d := driver.corner_dist(cid)
		if d > 250.0:
			break
		if driver.note_for(cid) == null and cid != driver._in_corner:
			var g := PaceNote.from_corner(track.corners[cid])
			g.dist = snappedf(d, 10.0)
			_submit(g.describe())
			parse_label.text = "示範報路：" + parse_label.text
			return


# ---------- 畫面 ----------

## 預定路線：依目前路書模擬接下來幾秒，畫成藍色帶子；會撞的地方變紅、標上紅點。
func _build_path_preview() -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = path_mesh
	var m := StandardMaterial3D.new()
	m.vertex_color_use_as_albedo = true
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	mi.material_override = m
	add_child(mi)
	crash_marker = MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = 2.2
	cyl.bottom_radius = 2.2
	cyl.height = 0.2
	crash_marker.mesh = cyl
	var cm := StandardMaterial3D.new()
	cm.albedo_color = Color(1, 0.15, 0.1, 0.9)
	cm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	cm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	cm.no_depth_test = true
	crash_marker.material_override = cm
	crash_marker.visible = false
	add_child(crash_marker)


func _update_path_preview() -> void:
	path_mesh.clear_surfaces()
	crash_marker.visible = false
	_predicted_crash = false
	minimap.predicted = PackedVector2Array()
	if not driver.started or driver._stopped:
		return
	var r := driver.predict(PREDICT_SECONDS)
	var pts: PackedVector2Array = r["points"]
	var crash: int = r["crash"]
	minimap.predicted = pts
	minimap.predicted_crash = crash
	if pts.size() < 2 or pts[0].distance_to(pts[-1]) < 1.0:
		return
	path_mesh.surface_begin(Mesh.PRIMITIVE_TRIANGLE_STRIP)
	for i in pts.size():
		var a := pts[maxi(i - 1, 0)]
		var b := pts[mini(i + 1, pts.size() - 1)]
		var d := (b - a).normalized()
		var nrm := Vector2(-d.y, d.x) * 0.45
		var fade := 1.0 - 0.6 * float(i) / pts.size()
		var col := Color(0.25, 0.85, 1.0, 0.85 * fade)
		if crash >= 0 and i >= crash - 2:
			col = Color(1.0, 0.2, 0.15, 0.95)
		for side in [1.0, -1.0]:
			path_mesh.surface_set_color(col)
			path_mesh.surface_add_vertex(Vector3(pts[i].x + nrm.x * side, 0.06, pts[i].y + nrm.y * side))
	path_mesh.surface_end()
	if crash >= 0:
		_predicted_crash = true
		crash_marker.visible = true
		crash_marker.position = Vector3(pts[-1].x, 0.3, pts[-1].y)

func _update_camera(delta: float) -> void:
	var target := Vector3(car.pos.x, 0, car.pos.y)
	if chase_cam:
		# 貼近車子的追尾俯視；遠處的路看右下角小地圖
		cam_yaw = lerp_angle(cam_yaw, car.yaw, 1.0 - exp(-3.0 * delta))
		var back := Vector3(sin(cam_yaw), 0, cos(cam_yaw))
		cam.global_position = target + back * 14.0 + Vector3.UP * 26.0
		cam.look_at(target - back * 16.0, Vector3.UP)
	else:
		var lo := Vector2(INF, INF)
		var hi := -lo
		for p in track.pts:
			lo = lo.min(p)
			hi = hi.max(p)
		var c := (lo + hi) * 0.5
		var ext := maxf(hi.x - lo.x, hi.y - lo.y)
		cam.global_position = Vector3(c.x, ext * 1.05, c.y + ext * 0.08)
		cam.look_at(Vector3(c.x, 0, c.y), Vector3.UP)


func _build_rally_hud() -> void:
	var root := _make_hud_root()

	notes_label = _panel_label(root, Vector2(16, 16))

	speech_label = _panel_label(root, Vector2(16, 16))
	speech_label.add_theme_font_size_override("font_size", 26)
	var sp := speech_label.get_parent() as Control
	sp.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_MINSIZE, 16)
	sp.grow_horizontal = Control.GROW_DIRECTION_BOTH

	hud_info = _panel_label(root, Vector2(16, 16))
	var ip := hud_info.get_parent() as Control
	ip.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT, Control.PRESET_MODE_MINSIZE, 16)
	ip.grow_horizontal = Control.GROW_DIRECTION_BEGIN

	# 右下角小地圖（在輸入框上方）
	minimap = Minimap.new()
	minimap.size = Vector2(280, 280)
	minimap.anchor_left = 1.0
	minimap.anchor_right = 1.0
	minimap.anchor_top = 1.0
	minimap.anchor_bottom = 1.0
	minimap.offset_left = -296
	minimap.offset_right = -16
	minimap.offset_top = -400
	minimap.offset_bottom = -120
	root.add_child(minimap)
	minimap.setup(track, driver)

	# 底部：解析結果 + 輸入框
	var bottom := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0, 0, 0, 0.6)
	sb.set_corner_radius_all(6)
	sb.set_content_margin_all(10)
	bottom.add_theme_stylebox_override("panel", sb)
	bottom.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE, Control.PRESET_MODE_MINSIZE, 16)
	bottom.grow_vertical = Control.GROW_DIRECTION_BEGIN
	root.add_child(bottom)
	var vb := VBoxContainer.new()
	bottom.add_child(vb)
	parse_label = Label.new()
	parse_label.text = "說「出發」開始。報路範例：「右90」「一百後 左45」「右迴轉」「左60接右90」「反了」「轉多一點」"
	vb.add_child(parse_label)
	var hb := HBoxContainer.new()
	vb.add_child(hb)
	input_box = LineEdit.new()
	input_box.placeholder_text = "輸入路書，Enter 送出"
	input_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	input_box.keep_editing_on_text_submit = true
	input_box.text_submitted.connect(_on_input_submitted)
	hb.add_child(input_box)
	var help := Label.new()
	help.text = "F1 示範｜F2 重來｜F3 除錯｜F4 鏡頭｜F5 換賽道｜Esc 離開"
	help.add_theme_font_size_override("font_size", 14)
	help.modulate = Color(1, 1, 1, 0.7)
	hb.add_child(help)
	input_box.grab_focus.call_deferred()


func _update_hud() -> void:
	# 路書佇列
	var lines: Array[String] = ["路書"]
	if driver.active != null:
		lines.append("▶ %s（%s）" % [driver.active.describe(false), "過彎中，已轉 %d°" % roundi(driver.exec_turned) if driver.executing == driver.active else "還有 %d m" % roundi(driver.corner_dist(driver.active_corner))])
	for k in driver.notes.size():
		var n := driver.notes[k]
		if n == driver.active:
			continue
		lines.append("%d. %s（還有 %d m）" % [k + 1, n.describe(false), roundi(driver.corner_dist(n.corner))])
	if lines.size() == 1:
		lines.append("（空的：前面的彎車手全速衝！）")
	notes_label.text = "\n".join(lines)

	# 車手說話
	var sp := speech_label.get_parent() as Control
	if not driver.started:
		sp.visible = true
		speech_label.text = "車手：「準備好了，說『出發』！」"
	else:
		sp.visible = car.time - driver.speech_time < SPEECH_SECONDS and not driver.speech.is_empty()
		speech_label.text = "車手：「%s」" % driver.speech

	# 右上資訊
	var info := "第 %d 圈｜%s" % [car.lap + 1, _fmt_time(car.lap_time())]
	info += "\n上一圈 %s｜最佳 %s" % [_fmt_time(car.last_lap), _fmt_time(car.best_lap)]
	info += "\n速度 %d km/h" % roundi(car.speed * 3.6)
	info += "\n撞車 %d 次" % driver.stats["crash"]
	if _predicted_crash:
		info += "\n⚠ 照目前路書會撞！"
	info += "\n賽道 %s" % ("手工" if track_seed < 0 else "#%d" % track_seed)
	if demo:
		info += "\n示範模式（F1 關閉）"
	if show_debug:
		info += "\n— 除錯 —\n目標 %d km/h｜油門 %.2f 煞車 %.2f\n執行 %s｜已轉 %d°\n滑移 %.2f｜草地 %s｜里程 %d m" % [
			roundi(driver.dbg.get("v_plan", 0.0) * 3.6), car.cmd_throttle, car.cmd_brake,
			driver.executing.describe(false) if driver.executing != null else "—", roundi(driver.exec_turned),
			car.slip, car.on_grass, roundi(driver.odo)]
	hud_info.text = info


# ---------- 紀錄 ----------

func _open_log() -> void:
	var stamp := Time.get_datetime_string_from_system().replace(":", "").replace("-", "").replace("T", "_")
	var path := ProjectSettings.globalize_path("res://data/rally_%s.jsonl" % stamp)
	_log_file = FileAccess.open(path, FileAccess.WRITE)
	_write_log({"kind": "start", "track_length": roundi(track.length),
		"track_seed": track_seed})


func _write_log(d: Dictionary) -> void:
	if _log_file != null:
		_log_file.store_line(JSON.stringify(d))
		_log_file.flush()


func _screenshot(path: String, frames: int) -> void:
	for i in frames:
		await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	if not path.is_absolute_path():
		path = ProjectSettings.globalize_path("res://" + path)
	img.save_png(path)
	print("截圖 → ", path)
	if OS.get_cmdline_user_args().has("--events"):
		for e in driver.events:
			print(JSON.stringify(e))
	get_tree().quit()
