class_name Voice
extends Node
## 按住說話：麥克風 → 靜音的「Record」匯流排上的 AudioEffectRecord → 放開時拿到 WAV 檔的位元組。
## 第一次按下才打開麥克風，之後一直開著（每次都開麥克風，開頭的字會被切掉）。
## 需要 project.godot 的 audio/driver/enable_input=true。

const BUS := "Record"
const MIN_SECONDS := 0.25  ## 比這短當成誤按

var recording := false
var _effect: AudioEffectRecord
var _mic: AudioStreamPlayer
var _t0 := 0


func _ready() -> void:
	var idx := AudioServer.get_bus_index(BUS)
	if idx < 0:
		AudioServer.add_bus()
		idx = AudioServer.bus_count - 1
		AudioServer.set_bus_name(idx, BUS)
		AudioServer.set_bus_mute(idx, true)  # 錄音就好，不要從喇叭放出自己的聲音
		AudioServer.add_bus_effect(idx, AudioEffectRecord.new())
	for i in AudioServer.get_bus_effect_count(idx):
		if AudioServer.get_bus_effect(idx, i) is AudioEffectRecord:
			_effect = AudioServer.get_bus_effect(idx, i)
	_effect.format = AudioStreamWAV.FORMAT_16_BITS


func _open_mic() -> bool:
	if _mic != null:
		return true
	if not ProjectSettings.get_setting("audio/driver/enable_input", false):
		push_warning("audio/driver/enable_input 沒開，錄不到聲音")
		return false
	_mic = AudioStreamPlayer.new()
	_mic.stream = AudioStreamMicrophone.new()
	_mic.bus = BUS
	add_child(_mic)
	_mic.play()
	return true


## 開始錄。回傳 false = 麥克風打不開。
func start() -> bool:
	if recording:
		return true
	if not _open_mic():
		return false
	_effect.set_recording_active(true)
	recording = true
	_t0 = Time.get_ticks_msec()
	return true


## 停止錄音，回傳 WAV 檔的位元組（太短或沒錄到就是空的）。
func stop() -> PackedByteArray:
	if not recording:
		return PackedByteArray()
	recording = false
	_effect.set_recording_active(false)
	var rec := _effect.get_recording()
	if rec == null or (Time.get_ticks_msec() - _t0) / 1000.0 < MIN_SECONDS:
		return PackedByteArray()
	var path := "user://ptt.wav"
	if rec.save_to_wav(path) != OK:
		return PackedByteArray()
	return FileAccess.get_file_as_bytes(path)


## 現在錄了幾秒（HUD 用）。
func seconds() -> float:
	return (Time.get_ticks_msec() - _t0) / 1000.0 if recording else 0.0
