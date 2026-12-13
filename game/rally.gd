extends Node3D
## 拉力領航模式（主場景）：玩家是領航員；車手不看路、不會自己回到路中間，只照玩家講的指令開。
## 打字時時間變得非常慢（子彈時間），可以看預定路線（藍色帶子＋距離刻度）決定要怎麼講。
## 指令用打字輸入，或按住 V 說話（Qwen3-ASR，在 nlu/server.py 裡）；
## 解析器有兩種（F6 切換）：規則（NoteParser）或 Laya 編碼器分類模型（nlu/server.py）。
## Laya 模式送出後子彈時間會維持到模型回覆；服務沒開或逾時就改用規則解析器。
##
## 命令列（放在 -- 之後）：
##   --seed 2 | --classic  隨機賽道的種子（預設 2）／改用原本的手工賽道
##   --demo                開場就開啟示範模式（自動領航員）
##   --ai 3                其他 AI 車的數量
##   --at 560              從賽道 560 m 處出發
##   --say "右三"          開場先送一句
##   --screenshot out.png [--frames 300] [--events]（結束時印出車手事件）
##   --nlu laya [--nlu_url http://127.0.0.1:8765]  用 Laya 解析（先開 nlu/server.py）
##
## 命令列工具（不開畫面，加 --headless）：
##   --bench [--seed 2] [--ai 3] [--only oracle]   不同品質路書的圈速比較（rally_bench.gd）
##   --parsetest [--parsefile in.txt --parseout out.jsonl]   規則解析器自我測試／批次解析
##   --trackinfo [--seed 2]                          印出賽道資訊
const SPEECH_SECONDS := 3.5
const PREDICT_SECONDS := 8.0
const PREDICT_EVERY_MS := 120  ## 預測路線多久更新一次（真實時間）
const SLOWMO := 0.06  ## 打字時的時間倍率
const TICK_EVERY := 50.0  ## 預定路線上每幾公尺標一個距離

static var next_seed := -1  ## 換賽道／重來時，重新載入場景前先記下種子
static var next_track: Track = null  ## 已經產生好的賽道（重新載入後直接用，不用再等）
const QUESTION_TIMEOUT_MS := 12000  ## 車手問了沒人回答，真實時間多久後放棄
const INPUT_HINT := "輸入指令（打字時子彈時間），Enter 送出；或按住 V 說話"
const PTT_KEY := KEY_V  ## 按住說話（輸入框有字時就是打字）
var _was_asking := false
var _gen_thread: Thread

var world: RaceWorld
var driver: Driver
var navigator: Navigator
var ai_nodes: Array[Node3D] = []
var tick_labels: Array[Label3D] = []
var note_labels: Array[Label3D] = []
var minimap: Minimap
var path_mesh := ImmediateMesh.new()
var crash_marker: MeshInstance3D
var _predict_at := 0
var _plan_view := 0.0  ## 0 = 貼近車子，1 = 打字時拉高往前看
var _predicted_crash := false
var track_seed := 2

var track: Track
var car: CarSim
var car_node: Node3D
var front_wheels: Array[Node3D] = []
var cam: Camera3D
var cam_yaw := 0.0
var chase_cam := true
var hud_info: Label

var notes_label: Label
var speech_label: Label
var parse_label: Label
var input_box: LineEdit
var show_debug := false

var demo := false
var nlu_mode := "rule"  ## rule／laya
var nlu: NluClient
var voice: Voice
var _nlu_status := ""  ## HUD 顯示：上一句的延遲或錯誤
var _order: Array = []

var _log_file: FileAccess
var _laps_logged := 0


func _ready() -> void:
	var args := _parse_args(OS.get_cmdline_user_args())
	if _run_cli(args):
		get_tree().quit()
		return
	if args.has("classic"):
		track = Track.new()
		track_seed = -1
	elif next_track != null:
		track = next_track
		track_seed = next_seed
		next_track = null
	else:
		track_seed = next_seed if next_seed >= 0 else int(args.get("seed", 2))
		track = Track.generate(track_seed)
	world = RaceWorld.new(track, int(args.get("ai", 3)))
	car = world.car
	driver = world.driver
	navigator = Navigator.new(world)
	_order = range(track.corners.size())
	_order.sort_custom(func(a, b): return track.corners[a]["start"] < track.corners[b]["start"])

	_build_world()
	_build_car()
	for a in world.ais:
		ai_nodes.append(_make_kart(a.color))
	_build_path_preview()
	_build_rally_hud()
	nlu = NluClient.new()
	add_child(nlu)
	voice = Voice.new()
	add_child(voice)
	voice.finished.connect(_on_voice)
	nlu_mode = str(args.get("nlu", "rule"))
	nlu.url = str(args.get("nlu_url", nlu.url))
	if nlu_mode == "laya":
		nlu.ensure_server()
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
	if args.has("keys") and next_seed < 0:  # 測試按鍵：--keys "F2@60,F5@200"（第幾幀按）
		_press_keys_later(str(args["keys"]))
	if args.has("type"):  # 測試子彈時間：輸入框先放著這段字
		_type_later(str(args["type"]), int(args.get("type_at", 200)))
	if args.has("screenshot"):
		_screenshot(str(args["screenshot"]), int(args.get("frames", 300)))
	else:
		_open_log()


## 換一條隨機賽道：在背景執行緒產生（要幾秒），遊戲照跑；好了再重新載入場景。
func _change_track() -> void:
	if _gen_thread != null:
		return  # 已經在產生了
	var sd := randi() % 100000
	_gen_thread = Thread.new()
	_gen_thread.start(func(): return Track.generate(sd))
	_gen_seed = sd
	print("換賽道：種子 %d（產生中）" % sd)


var _gen_seed := -1


func _poll_track_gen() -> void:
	if _gen_thread == null or _gen_thread.is_alive():
		return
	var t: Track = _gen_thread.wait_to_finish()
	_gen_thread = null
	next_track = t
	next_seed = _gen_seed
	_reload()


## 重新載入場景（延到這一幀結束，避免之後的程式碰到已經離開場景樹的節點）。
func _reload() -> void:
	if _reloading:
		return
	_reloading = true
	get_tree().reload_current_scene.call_deferred()


var _reloading := false


func _exit_tree() -> void:
	if _gen_thread != null:
		_gen_thread.wait_to_finish()
	Engine.time_scale = 1.0


## 測試用：在指定的幀送出真的按鍵事件（走 _input，跟玩家按一樣）。
## 用 Engine 的計數，場景重新載入後也繼續。
static func _press_keys_later(spec: String) -> void:
	var tree := Engine.get_main_loop() as SceneTree
	var plan := []
	for item in spec.split(","):
		var kv := item.split("@")
		plan.append([OS.find_keycode_from_string(kv[0]), int(kv[1])])
	var frame := 0
	for kp in plan:
		while frame < kp[1]:
			await tree.process_frame
			frame += 1
		var ev := InputEventKey.new()
		ev.keycode = kp[0]
		ev.pressed = true
		print("按鍵 %s（第 %d 幀）" % [OS.get_keycode_string(kp[0]), frame])
		Input.parse_input_event(ev)
		await tree.process_frame
		var up := ev.duplicate()
		up.pressed = false
		Input.parse_input_event(up)


func _type_later(text: String, frame: int) -> void:
	for i in frame:
		await get_tree().process_frame
	input_box.text = text


func _physics_process(delta: float) -> void:
	if driver == null:
		return
	if demo:
		var say := navigator.tick()
		if not say.is_empty():
			_submit(say, true)
			parse_label.text = "示範領航：" + parse_label.text
	world.step(delta)
	if car.lap > _laps_logged:
		_laps_logged = car.lap
		_write_log({"kind": "lap", "lap": car.lap, "time": snappedf(car.last_lap, 0.01),
			"bumps": car.bumps, "stats": driver.stats.duplicate()})


func _process(delta: float) -> void:
	if driver == null:
		return
	# 子彈時間：正在打字（輸入框有字，或輸入法正在選字）時，時間變得非常慢
	var typing := input_box.has_focus() and (not input_box.text.is_empty() or input_box.has_ime_text())
	# 等模型回覆、車手在等你回答時也維持子彈時間
	Engine.time_scale = SLOWMO if typing or nlu.busy() or driver.asking() or voice.recording or voice.finishing else 1.0
	if voice.recording:
		parse_label.text = "🎙 說吧… %.1f 秒（放開 V 送出）" % voice.seconds()
	if driver.asking() and not voice.recording and not nlu.busy():
		if Time.get_ticks_msec() - int(driver.question["t_ms"]) > QUESTION_TIMEOUT_MS:
			driver.drop_question()
		elif not _was_asking:
			input_box.grab_focus()
	_was_asking = driver.asking()
	input_box.placeholder_text = ("車手在問「%s」直接回答就好（例如 現在、前面、等一下、右）" % driver.speech
		if driver.asking() else INPUT_HINT)
	car_node.position = Vector3(car.pos.x, 0, car.pos.y)
	car_node.rotation.y = car.yaw
	for w in front_wheels:
		w.rotation.y = -car.wheel_angle()
	_update_camera(delta)
	_update_hud()
	for k in ai_nodes.size():
		var ac: CarSim = world.ais[k].car
		ai_nodes[k].position = Vector3(ac.pos.x, 0, ac.pos.y)
		ai_nodes[k].rotation.y = ac.yaw
	_poll_track_gen()
	if Time.get_ticks_msec() >= _predict_at:
		_predict_at = Time.get_ticks_msec() + PREDICT_EVERY_MS
		_update_path_preview()
	minimap.queue_redraw()


func _input(event: InputEvent) -> void:
	if _push_to_talk(event):
		get_viewport().set_input_as_handled()
		return
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	if event.keycode in [KEY_F1, KEY_F2, KEY_F3, KEY_F4, KEY_F5, KEY_F6, KEY_F11, KEY_ESCAPE]:
		get_viewport().set_input_as_handled()  # 要在重新載入場景之前（之後這個節點就不在樹上了）
	match event.keycode:
		KEY_F1:
			demo = not demo
		KEY_F2:
			next_seed = track_seed
			next_track = track
			_reload()
		KEY_F3:
			show_debug = not show_debug
		KEY_F4:
			chase_cam = not chase_cam
		KEY_F5:
			_change_track()
		KEY_F6:
			nlu_mode = "laya" if nlu_mode == "rule" else "rule"
			_nlu_status = ""
			if nlu_mode == "laya":
				nlu.ensure_server()
		KEY_F11:
			var full := DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_FULLSCREEN
			DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED if full else DisplayServer.WINDOW_MODE_FULLSCREEN)
		KEY_ESCAPE:
			get_tree().quit()


# ---------- 輸入 ----------

## 放開 V、尾巴收完：存檔（data/voice/，之後做真人測試集）再送去辨識。
func _on_voice(wav: PackedByteArray) -> void:
	if wav.is_empty():
		parse_label.text = "🎙 太短了，按住 V 再說一次"
		return
	var path := ""
	if _log_file != null:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://data/voice"))
		path = "data/voice/%s.wav" % Time.get_datetime_string_from_system().replace(":", "")
		var f := FileAccess.open("res://" + path, FileAccess.WRITE)
		if f != null:
			f.store_buffer(wav)
			f.close()
	parse_label.text = "🎙 辨識中…"
	nlu.asr(wav, func(ok: bool, text: String, info: Dictionary) -> void:
		if not is_inside_tree():
			return
		if not ok:
			parse_label.text = "🎙 %s" % info.get("error", "辨識失敗")
			return
		if text.strip_edges().is_empty():
			parse_label.text = "🎙 沒聽到，再說一次"
			return
		_submit(text, false, {"asr_ms": info.get("ms", 0), "rtt_ms": info.get("rtt", 0), "raw": info.get("raw", ""),
			"wav": path}))

## 按住 V 說話。輸入框裡已經有字（正在打字）時 V 就是打字。回傳 true = 這個按鍵已經處理掉了。
func _push_to_talk(event: InputEvent) -> bool:
	if not (event is InputEventKey and event.keycode == PTT_KEY):
		return false
	if event.pressed:
		if voice.recording:
			return true  # 按住時的重複按鍵
		if event.echo or not input_box.text.is_empty() or input_box.has_ime_text():
			return false
		nlu.ensure_server()
		if not voice.start():
			parse_label.text = "麥克風沒開（project.godot 的 audio/driver/enable_input）"
		return true
	if not voice.recording:
		return false
	parse_label.text = "🎙 …"
	voice.stop()  # 多收一點尾巴後會發出 finished → _on_voice（太短的話馬上發出空的）
	return true


## voice = 語音輸入的資訊（辨識時間、模型原始輸出），打字就是空的。
func _submit(text: String, by_demo := false, voice_info := {}) -> void:
	text = text.strip_edges()
	if text.is_empty():
		return
	var context := _gold_context()  # 說出口的當下（模型回覆前）
	# 車手在等回答：規則版先試著當成簡短回答；Laya 版把問題一起送給模型判斷
	var asked: String = driver.question["slot"] if driver.asking() and not by_demo else ""
	var rule := NoteParser.parse_with_question(text, asked, driver.question_note() if not asked.is_empty() else null)
	context["asked"] = asked
	var history := driver.history_for_nlu()  # 之前講過、還沒做完的指令：「不要向右急轉了」要知道是哪一條
	context["history"] = history
	if not voice_info.is_empty():
		context["voice"] = voice_info
	if nlu_mode != "laya" or by_demo:
		_apply(text, rule, "rule", context, {})
		return
	parse_label.text = "「%s」→ 車手想一下…" % text
	nlu.parse(text, func(ok: bool, acts: Array, info: Dictionary) -> void:
		if not is_inside_tree():
			return
		if ok:
			_nlu_status = "Laya %d ms" % info["ms"]
			_apply(text, acts, "laya", context, info, rule)
		else:
			_nlu_status = "%s → 改用規則" % info.get("error", "失敗")
			_apply(text, rule, "rule_fallback", context, info), asked, history)


func _apply(text: String, actions: Array, parser: String, context: Dictionary, info: Dictionary, rule := []) -> void:
	driver.apply(actions)
	var tag: String = {"laya": "［Laya］", "rule_fallback": "［規則・備援］"}.get(parser, "")
	if context.has("voice"):
		tag = "🎙" + tag
	parse_label.text = "%s「%s」→ %s" % [tag, text, NoteParser.describe(actions)]
	var entry := {"kind": "input", "text": text, "parser": parser, "actions": actions.map(driver._action_dict),
		"context": context}
	if parser != "rule":
		entry["rule_actions"] = (rule if not rule.is_empty() else actions).map(driver._action_dict)
		entry["nlu"] = info
	_write_log(entry)


func _on_input_submitted(text: String) -> void:
	_submit(text)
	input_box.clear()


## 研究用：說這句話當下的狀況（之後拿來當標註）：前方的彎、車子離中心線多遠、還沒做的指令。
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
			ahead.append({"dir": c["dir"], "angle": c["angle_deg"], "dist": roundi(track.dist_along(car.idx, c["start"]))})
			if ahead.size() >= 2:
				break
	return {
		"t": snappedf(car.time, 0.01), "speed_kmh": roundi(car.speed * 3.6),
		"lateral": snappedf(car.lateral, 0.1),
		"heading_err": roundi(rad_to_deg(track.heading_error(car.yaw, car.idx))),
		"queue": driver.queue().map(func(q): return q["note"].to_dict().merged({"in": roundi(q["dist"])})),
		"corners_ahead": ahead,
	}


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


func _label3d(size: int, col: Color) -> Label3D:
	var l := Label3D.new()
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.no_depth_test = true
	l.font_size = size
	l.outline_size = 8
	l.modulate = col
	l.fixed_size = true  # 鏡頭拉遠時字也一樣大
	l.pixel_size = 0.0011
	var font := SystemFont.new()
	font.font_names = PackedStringArray(["Noto Sans CJK TC", "Noto Sans TC", "Noto Sans CJK SC", "sans-serif"])
	l.font = font
	add_child(l)
	return l


## 距離刻度與指令標記：用到幾個就開幾個，多的藏起來。
func _place_labels(pool: Array[Label3D], items: Array, size: int, col: Color) -> void:
	while pool.size() < items.size():
		pool.append(_label3d(size, col))
	for k in pool.size():
		pool[k].visible = k < items.size()
		if k < items.size():
			var p: Vector2 = items[k]["pos"]
			pool[k].position = Vector3(p.x, 1.5, p.y)
			pool[k].text = items[k]["text"]


func _update_path_preview() -> void:
	path_mesh.clear_surfaces()
	crash_marker.visible = false
	_predicted_crash = false
	minimap.predicted = PackedVector2Array()
	# 指令開始的位置（照計畫路線）
	_place_labels(note_labels, driver.maneuver_starts() if driver.started else [], 40, Color(1.0, 0.9, 0.3))
	if not driver.started or driver._stopped:
		_place_labels(tick_labels, [], 32, Color.WHITE)
		return
	var r := world.predict(PREDICT_SECONDS)
	minimap.ai_predicted = r["ais"]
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
		var nrm := Vector2(-d.y, d.x) * lerpf(0.45, 1.6, _plan_view)
		var fade := 1.0 - 0.6 * float(i) / pts.size()
		var col := Color(0.25, 0.85, 1.0, 0.85 * fade)
		if crash >= 0 and i >= crash - 2:
			col = Color(1.0, 0.2, 0.15, 0.95)
		for side in [1.0, -1.0]:
			path_mesh.surface_set_color(col)
			path_mesh.surface_add_vertex(Vector3(pts[i].x + nrm.x * side, 0.06, pts[i].y + nrm.y * side))
	path_mesh.surface_end()
	# 每 50 m 標一個距離（從車子算起，沿預定路線）
	var ticks := []
	var acc := 0.0
	var next := TICK_EVERY
	for i in range(1, pts.size()):
		acc += pts[i].distance_to(pts[i - 1])
		if acc >= next:
			ticks.append({"pos": pts[i], "text": str(roundi(next))})
			next += TICK_EVERY
	_place_labels(tick_labels, ticks, 32, Color(0.85, 0.97, 1.0))
	if crash >= 0:
		_predicted_crash = true
		crash_marker.visible = true
		crash_marker.position = Vector3(pts[-1].x, 0.3, pts[-1].y)

func _update_camera(delta: float) -> void:
	var target := Vector3(car.pos.x, 0, car.pos.y)
	if chase_cam:
		# 貼近車子的追尾俯視；遠處的路看右下角小地圖
		# 打字（子彈時間）時鏡頭拉高、往前看，才看得到遠處的彎；用真實時間平滑
		var real_dt := delta / maxf(Engine.time_scale, 0.001)
		_plan_view = move_toward(_plan_view, 1.0 if Engine.time_scale < 1.0 else 0.0, real_dt * 2.5)
		var pv := smoothstep(0.0, 1.0, _plan_view)
		cam_yaw = lerp_angle(cam_yaw, car.yaw, 1.0 - exp(-3.0 * real_dt))
		var back := Vector3(sin(cam_yaw), 0, cos(cam_yaw))
		# 打字時：鏡頭往後、往上拉，車子在畫面下方 1/3，前面 150 m 左右的路看得到
		cam.global_position = target + back * lerpf(18.0, 42.0, pv) + Vector3.UP * lerpf(34.0, 62.0, pv)
		cam.look_at(target - back * lerpf(24.0, 30.0, pv), Vector3.UP)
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
	minimap.ai_cars = world.ais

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
	parse_label.text = "打字時時間會變慢。範例：「出發」「100後右90」「50後左45接右30」「靠左2公尺」「從右超車」「早一點」「反了」「煞」"
	vb.add_child(parse_label)
	var hb := HBoxContainer.new()
	vb.add_child(hb)
	input_box = LineEdit.new()
	input_box.placeholder_text = INPUT_HINT
	input_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	input_box.keep_editing_on_text_submit = true
	input_box.text_submitted.connect(_on_input_submitted)
	hb.add_child(input_box)
	var help := Label.new()
	help.text = "F1 示範｜F2 重來｜F3 除錯｜F4 鏡頭｜F5 換賽道｜F6 解析器｜F11 全螢幕｜Esc 離開"
	help.add_theme_font_size_override("font_size", 14)
	help.modulate = Color(1, 1, 1, 0.7)
	hb.add_child(help)
	input_box.grab_focus.call_deferred()


func _update_hud() -> void:
	# 指令佇列
	var lines: Array[String] = ["指令"]
	for q in driver.queue():
		var n: PaceNote = q["note"]
		if q["dist"] > 0.0:
			lines.append("%s（再 %d m）" % [n.describe(false), roundi(q["dist"])])
		elif n.kind == "corner":
			lines.append("▶ %s（轉中 %d%%）" % [n.describe(false), roundi(q["progress"] * 100.0)])
		else:
			lines.append("▶ %s（進行中）" % n.describe(false))
	if lines.size() == 1:
		lines.append("（沒有指令：車子會一直直直開）")
	notes_label.text = "\n".join(lines)

	# 車手說話
	var sp := speech_label.get_parent() as Control
	if not driver.started:
		sp.visible = true
		speech_label.text = "車手：「準備好了，說『出發』！」"
	else:
		sp.visible = (car.time - driver.speech_time < SPEECH_SECONDS or driver.asking()) and not driver.speech.is_empty()
		speech_label.text = "車手：「%s」" % driver.speech

	# 右上資訊
	var info := "第 %d 圈｜%s" % [car.lap + 1, _fmt_time(car.lap_time())]
	info += "\n上一圈 %s｜最佳 %s" % [_fmt_time(car.last_lap), _fmt_time(car.best_lap)]
	info += "\n速度 %d km/h" % roundi(car.speed * 3.6)
	info += "\n撞牆 %d 次｜撞車 %d 次" % [driver.stats["crash"], driver.stats["car_hit"]]
	info += "\n名次 %d / %d" % [_position(), world.ais.size() + 1]
	if Engine.time_scale < 1.0:
		info += "\n⏱ 子彈時間"
	if _gen_thread != null:
		info += "\n⏳ 產生新賽道中…"
	if _predicted_crash:
		info += "\n⚠ 照目前指令會撞！"
	info += "\n賽道 %s" % ("手工" if track_seed < 0 else "#%d" % track_seed)
	if demo:
		info += "\n示範模式（F1 關閉）"
	info += "\n解析：%s（F6 切換）" % ("Laya 模型" if nlu_mode == "laya" else "規則")
	if nlu_mode == "laya":
		var st := nlu.status_text()
		if not st.is_empty():
			info += "\n" + st
		elif not _nlu_status.is_empty():
			info += "\n" + _nlu_status
	if nlu.busy():
		info += "\n🤔 模型解析中…"
	if show_debug:
		info += "\n— 除錯 —\n目標 %d km/h｜油門 %.2f 煞車 %.2f\n離中心 %.1f m｜方向差 %d°\n滑移 %.2f｜草地 %s｜里程 %d m" % [
			roundi(driver.dbg.get("v_plan", 0.0) * 3.6), car.cmd_throttle, car.cmd_brake,
			car.lateral, roundi(rad_to_deg(track.heading_error(car.yaw, car.idx))),
			car.slip, car.on_grass, roundi(driver.s_car)]
	hud_info.text = info


## 名次：依（圈數, 賽道進度）排。
func _position() -> int:
	var mine := car.lap * track.length + car.progress
	var pos := 1
	for a in world.ais:
		if a.car.lap * track.length + a.car.progress > mine:
			pos += 1
	return pos


func _make_kart(col: Color) -> Node3D:
	var node := Node3D.new()
	add_child(node)
	_box(Vector3(1.9, 0.55, 4.2), Vector3(0, 0.55, 0), col, node)
	_box(Vector3(1.5, 0.45, 1.8), Vector3(0, 1.0, 0.3), Color(0.15, 0.17, 0.22), node)
	for z in [-1.3, 1.3]:
		for x in [-1.0, 1.0]:
			_box(Vector3(0.35, 0.7, 0.7), Vector3(x, 0.35, z), Color(0.05, 0.05, 0.05), node)
	return node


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
		if not is_inside_tree():
			return  # 場景被重新載入了（換賽道），交給新的場景截圖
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


# ---------- 場景與 HUD 共用 ----------


func _build_world() -> void:
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0.55, 0.72, 0.88)
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color(0.75, 0.78, 0.85)
	e.ambient_light_energy = 0.6
	env.environment = e
	add_child(env)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-55, -35, 0)
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 150.0
	add_child(sun)

	var view := TrackView.new()
	add_child(view)
	view.build(track)

	cam = Camera3D.new()
	cam.fov = 55.0
	cam.far = 2000.0
	add_child(cam)
	cam.make_current()


func _box(size: Vector3, pos: Vector3, color: Color, parent: Node3D) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.position = pos
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	mi.material_override = m
	parent.add_child(mi)
	return mi


func _build_car() -> void:
	car_node = Node3D.new()
	add_child(car_node)
	# 車頭朝 -z
	_box(Vector3(1.9, 0.55, 4.2), Vector3(0, 0.55, 0), Color(0.85, 0.2, 0.15), car_node)
	_box(Vector3(1.5, 0.45, 1.8), Vector3(0, 1.0, 0.3), Color(0.15, 0.17, 0.22), car_node)
	_box(Vector3(1.9, 0.08, 0.5), Vector3(0, 0.95, 1.9), Color(0.1, 0.1, 0.1), car_node)  # 尾翼
	for z in [-1.3, 1.3]:
		for x in [-1.0, 1.0]:
			var pivot := Node3D.new()
			pivot.position = Vector3(x, 0.35, z)
			car_node.add_child(pivot)
			_box(Vector3(0.35, 0.7, 0.7), Vector3.ZERO, Color(0.05, 0.05, 0.05), pivot)
			if z < 0:
				front_wheels.append(pivot)


## HUD 根節點（含中文字型）。
func _make_hud_root() -> Control:
	var layer := CanvasLayer.new()
	add_child(layer)
	var font := SystemFont.new()
	font.font_names = PackedStringArray(["Noto Sans CJK TC", "Noto Sans TC", "Noto Sans CJK SC", "sans-serif"])
	var theme := Theme.new()
	theme.default_font = font
	theme.default_font_size = 18
	var root := Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.theme = theme
	layer.add_child(root)
	return root


func _panel_label(parent: Control, pos: Vector2) -> Label:
	var panel := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0, 0, 0, 0.55)
	sb.set_corner_radius_all(6)
	sb.set_content_margin_all(10)
	panel.add_theme_stylebox_override("panel", sb)
	panel.position = pos
	parent.add_child(panel)
	var label := Label.new()
	panel.add_child(label)
	return label


static func _fmt_time(t: float) -> String:
	if is_inf(t):
		return "--:--.--"
	return "%d:%05.2f" % [int(t) / 60, fmod(t, 60.0)]


static func _parse_args(args: PackedStringArray) -> Dictionary:
	var out := {}
	var i := 0
	while i < args.size():
		var a := args[i]
		if a.begins_with("--"):
			var key := a.substr(2)
			if i + 1 < args.size() and not args[i + 1].begins_with("--"):
				out[key] = args[i + 1]
				i += 1
			else:
				out[key] = true
		i += 1
	return out


## 命令列工具；有處理就回傳 true（呼叫端接著結束程式）。
static func _run_cli(args: Dictionary) -> bool:
	if args.has("bench"):
		RallyBench.run(args)
	elif args.has("parsetest"):
		if args.has("parsefile"):
			RallyBench.parse_file(str(args["parsefile"]), str(args.get("parseout", "user://parsed.jsonl")))
		else:
			RallyBench.parse_test()
	elif args.has("trackinfo"):
		var t := Track.generate(int(args["seed"])) if args.has("seed") else Track.new()
		if args.has("seed"):
			print("種子 %d" % t.seed_used)
		print(t.summary())
	else:
		return false
	return true
