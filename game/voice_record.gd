extends SceneTree
## 錄語音辨識評測集：照 nlu/asr_script.txt 一句一句唸。
##   godot --path . --script res://game/voice_record.gd
## 按住 V 唸畫面上的句子，放開存檔；Backspace 回上一句重錄，S 跳過，Esc 結束。
## 存到 data/voice_script/<編號>.wav，對照表 data/voice_script/truth.tsv（重錄會蓋掉同一個編號）。
const SCRIPT := "res://nlu/asr_script.txt"
const OUT := "res://data/voice_script"

var lines: PackedStringArray = []
var i := 0
var voice: Voice
var label: Label
var status: Label


func _initialize() -> void:
	for l in FileAccess.get_file_as_string(SCRIPT).split("\n"):
		l = l.strip_edges()
		if l != "" and not l.begins_with("#"):
			lines.append(l)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT))
	var ui := Control.new()
	ui.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.add_child(ui)
	label = Label.new()
	label.add_theme_font_size_override("font_size", 64)
	label.position = Vector2(60, 120)
	ui.add_child(label)
	status = Label.new()
	status.add_theme_font_size_override("font_size", 24)
	status.position = Vector2(60, 60)
	ui.add_child(status)
	voice = Voice.new()
	ui.add_child(voice)
	voice.finished.connect(_on_voice)
	_show("按住 V 唸，放開存檔　Backspace 重錄上一句　S 跳過　Esc 結束")


func _show(msg: String) -> void:
	if i >= lines.size():
		label.text = "錄完了，謝謝！（Esc 結束）"
	else:
		label.text = lines[i]
	status.text = "%d / %d　%s" % [mini(i + 1, lines.size()), lines.size(), msg]


var _prev := {}


## 按鍵剛按下（SceneTree 收不到 _input，用輪詢）。
func _pressed(k: Key) -> bool:
	var now := Input.is_key_pressed(k)
	var was: bool = _prev.get(k, false)
	_prev[k] = now
	return now and not was


func _process(_dt: float) -> bool:
	if Input.is_key_pressed(KEY_ESCAPE):
		return true
	var v := Input.is_key_pressed(KEY_V)
	if v and not voice.recording and not voice.finishing and i < lines.size():
		voice.start()
	elif not v and voice.recording:
		voice.stop()
	if voice.recording:
		status.text = "🎙 %.1f 秒" % voice.seconds()
	if _pressed(KEY_BACKSPACE) and i > 0 and not voice.recording:
		i -= 1
		_show("重錄這句")
	if _pressed(KEY_S) and i < lines.size() and not voice.recording:
		i += 1
		_show("跳過")
	return false


func _on_voice(wav: PackedByteArray) -> void:
	if wav.is_empty():
		_show("太短了，再唸一次")
		return
	var name := "%02d.wav" % (i + 1)
	var f := FileAccess.open(OUT + "/" + name, FileAccess.WRITE)
	f.store_buffer(wav)
	f.close()
	_write_truth(name, lines[i])
	i += 1
	_show("存好了：" + name)


func _write_truth(name: String, text: String) -> void:
	var path := OUT + "/truth.tsv"
	var rows := {}
	if FileAccess.file_exists(path):
		for l in FileAccess.get_file_as_string(path).split("\n"):
			var c := l.split("\t")
			if c.size() == 2:
				rows[c[0]] = c[1]
	rows[name] = text
	var keys := rows.keys()
	keys.sort()
	var f := FileAccess.open(path, FileAccess.WRITE)
	for k in keys:
		f.store_line("%s\t%s" % [k, rows[k]])
	f.close()
