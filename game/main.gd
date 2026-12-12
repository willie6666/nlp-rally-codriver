extends Node3D
## 直接操控模式（舊原型）：玩家指令直接改油門／方向等級。拉力領航模式見 rally.gd（繼承本檔）。
## 執行：godot --path . res://game/main.tscn
##
## 命令列模式（放在 -- 之後）：
##   --datagen --n 2000 --seed 1 --out data/gen.jsonl [--from data/rec.jsonl]
##   --trackinfo
##   --bench [--vision 20]（拉力：不同品質路書的圈速比較）
##   --parsetest（路書解析器自我測試）
##   --selftest（用規則下指令繞一圈，檢查賽道與計圈）
##   --screenshot out.png [--frames 180]
##   --at 600（從賽道 600 m 處出發）

const RECORD_INTERVAL := 0.3

## 鍵盤開發模式：每個鍵送出和模型相同的指令（油門 id, 方向 id）。
const KEYMAP := {
	KEY_W: ["up", "same"], KEY_S: ["down", "same"], KEY_F: ["full", "same"],
	KEY_C: ["coast", "same"], KEY_B: ["brake", "same"], KEY_SPACE: ["brake_hard", "same"],
	KEY_R: ["reverse", "same"],
	KEY_A: ["same", "left"], KEY_D: ["same", "right"],
	KEY_Q: ["same", "nudge_left"], KEY_E: ["same", "nudge_right"],
	KEY_X: ["same", "center"], KEY_G: ["same", "flip"],
}
const HELP := "W 加速｜S 減速｜F 全速｜C 滑行｜B 煞車｜空白 急煞｜R 倒車\nA/D 左/右一級（Shift 打到底）｜Q/E 左/右點一下｜X 回正｜G 反向\nF5 錄製狀態｜F2 回起點｜V 切換鏡頭｜Tab 顯示模型輸入｜Esc 離開"

var track: Track
var car: CarSim
var car_node: Node3D
var front_wheels: Array[Node3D] = []
var cam: Camera3D
var cam_yaw := 0.0
var chase_cam := true

var hud_state: Label
var hud_info: Label
var hud_help: Label
var show_state := true

var recording := false
var rec_file: FileAccess
var rec_path := ""
var rec_timer := 0.0
var rec_count := 0
var last_text := ""  ## 上一句指令的文字（鍵盤模式下是指令名稱）


func _ready() -> void:
	var args := _parse_args(OS.get_cmdline_user_args())
	if args.has("datagen"):
		DataGen.run(args)
		get_tree().quit()
		return
	if args.has("bench"):
		RallyBench.run(args)
		get_tree().quit()
		return
	if args.has("parsetest"):
		if args.has("parsefile"):
			RallyBench.parse_file(str(args["parsefile"]), str(args.get("parseout", "user://parsed.jsonl")))
		else:
			RallyBench.parse_test()
		get_tree().quit()
		return
	if args.has("selftest"):
		DataGen.selftest()
		get_tree().quit()
		return
	track = Track.new()
	if args.has("trackinfo"):
		if args.has("seed"):
			track = Track.generate(int(args["seed"]))
			print("種子 %d" % track.seed_used)
		print(track.summary())
		get_tree().quit()
		return
	car = CarSim.new(track)
	_build_world()
	_build_car()
	_build_hud()
	cam_yaw = car.yaw
	if args.has("at"):  # 從賽道上某個距離（公尺）出發，方便測試
		var i := int(float(args["at"]) / track.ds) % track.n
		car.set_pose(track.pts[i], track.yaws[i], 0.0)
		cam_yaw = car.yaw
	if args.has("screenshot"):
		_screenshot(str(args["screenshot"]), int(args.get("frames", 180)))


func _physics_process(delta: float) -> void:
	if car == null:
		return
	car.step(delta)
	if recording:
		rec_timer += delta
		if rec_timer >= RECORD_INTERVAL:
			rec_timer -= RECORD_INTERVAL
			_record_state()


func _process(delta: float) -> void:
	if car == null:
		return
	car_node.position = Vector3(car.pos.x, 0, car.pos.y)
	car_node.rotation.y = car.yaw
	for w in front_wheels:
		w.rotation.y = -car.wheel_angle()
	_update_camera(delta)
	_update_hud()


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	var key: Key = event.keycode
	if KEYMAP.has(key):
		var cmd: Array = KEYMAP[key]
		if event.shift_pressed and key == KEY_A:
			cmd = ["same", "hard_left"]
		elif event.shift_pressed and key == KEY_D:
			cmd = ["same", "hard_right"]
		send_command(cmd[0], cmd[1], "")
		return
	match key:
		KEY_F5:
			_toggle_recording()
		KEY_F2:
			car.reset_to_start()
			last_text = ""
		KEY_V:
			chase_cam = not chase_cam
		KEY_TAB:
			show_state = not show_state
		KEY_ESCAPE:
			get_tree().quit()


## 所有指令（鍵盤、之後的模型）都從這裡進來。text 為玩家原話；空字串時用選項名稱代替。
func send_command(t_id: String, s_id: String, text: String) -> void:
	if text.is_empty():
		var parts: Array[String] = []
		if t_id != "same":
			parts.append(ControlSpec.option("throttle", t_id)["label"])
		if s_id != "same":
			parts.append(ControlSpec.option("steer", s_id)["label"])
		text = "、".join(parts)
	var res := car.apply_command(t_id, s_id, text)
	if not (t_id in ["same", "unclear"] and s_id in ["same", "unclear"]):
		last_text = text
	if res["unclear"]:
		print("（聽不懂，請再說一次）")


func current_state_text() -> String:
	return StateText.render(StateText.build(car), last_text)


# ---------- 錄製 ----------

func _toggle_recording() -> void:
	recording = not recording
	if recording:
		var stamp := Time.get_datetime_string_from_system().replace(":", "").replace("-", "").replace("T", "_")
		rec_path = ProjectSettings.globalize_path("res://data/rec_%s.jsonl" % stamp)
		rec_file = FileAccess.open(rec_path, FileAccess.WRITE)
		rec_count = 0
		rec_timer = 0.0
		print("開始錄製 → ", rec_path)
	else:
		rec_file.close()
		print("停止錄製，共 %d 筆" % rec_count)


func _record_state() -> void:
	var st := StateText.build(car)
	var rec := {
		"src": "kbd",
		"id": "k_%s_%05d" % [rec_path.get_file().get_basename(), rec_count],
		"pose": car.pose(),
		"state": st,
		"text": StateText.render(st, ControlSpec.prev_placeholder()),
		"prev_label": last_text,
	}
	rec_file.store_line(JSON.stringify(rec))
	rec_count += 1


# ---------- 場景 ----------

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


func _update_camera(delta: float) -> void:
	var target := Vector3(car.pos.x, 0, car.pos.y)
	if chase_cam:
		# 追尾俯視：鏡頭跟著車頭方向轉，畫面左右 = 車的左右
		cam_yaw = lerp_angle(cam_yaw, car.yaw, 1.0 - exp(-2.5 * delta))
		var back := Vector3(sin(cam_yaw), 0, cos(cam_yaw))
		cam.global_position = target + back * 20.0 + Vector3.UP * 42.0
		cam.look_at(target - back * 22.0, Vector3.UP)
	else:
		# 固定北方朝上
		cam.global_position = target + Vector3(0, 55, 18)
		cam.look_at(target, Vector3.UP)


# ---------- HUD ----------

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


func _build_hud() -> void:
	var root := _make_hud_root()

	hud_state = _panel_label(root, Vector2(16, 16))
	hud_info = _panel_label(root, Vector2(16, 16))
	hud_info.get_parent().set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT, Control.PRESET_MODE_MINSIZE, 16)
	hud_info.get_parent().grow_horizontal = Control.GROW_DIRECTION_BEGIN
	hud_help = _panel_label(root, Vector2(16, 16))
	hud_help.add_theme_font_size_override("font_size", 15)
	hud_help.get_parent().set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT, Control.PRESET_MODE_MINSIZE, 16)
	hud_help.get_parent().grow_vertical = Control.GROW_DIRECTION_BEGIN
	hud_help.text = HELP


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


func _update_hud() -> void:
	hud_state.get_parent().visible = show_state
	if show_state:
		hud_state.text = "模型看到的狀態：\n" + current_state_text()
	var info := "第 %d 圈｜%s" % [car.lap + 1, _fmt_time(car.lap_time())]
	info += "\n上一圈 %s｜最佳 %s" % [_fmt_time(car.last_lap), _fmt_time(car.best_lap)]
	info += "\n撞牆 %d 次" % car.bumps
	if recording:
		info += "\n● 錄製中 %d 筆" % rec_count
	hud_info.text = info


static func _fmt_time(t: float) -> String:
	if is_inf(t):
		return "--:--.--"
	return "%d:%05.2f" % [int(t) / 60, fmod(t, 60.0)]


# ---------- 其他 ----------

func _screenshot(path: String, frames: int) -> void:
	send_command("up", "same", "")
	send_command("up", "same", "")
	for i in frames:
		await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	if not path.is_absolute_path():
		path = ProjectSettings.globalize_path("res://" + path)
	img.save_png(path)
	print("截圖 → ", path)
	get_tree().quit()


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
