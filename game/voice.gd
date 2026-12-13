class_name Voice
extends Node
## 按住說話：麥克風 → 靜音的「Record」匯流排上的 AudioEffectCapture → 自己組成 WAV。
## 麥克風一開始就打開、一直收（開麥克風要時間，按下才開會切掉開頭的字）；
## 沒在錄的時候只留最近 PREROLL 秒，按下時把這段接在前面（人常常比按鍵早一點開口）；
## 放開後再多收 TAIL 秒才結束（麥克風有延遲，放開當下最後一個字還沒進來）。
## 需要 project.godot 的 audio/driver/enable_input=true。

signal finished(wav: PackedByteArray)  ## stop() 之後、多收完 TAIL 秒才發出；太短就是空的

const BUS := "Record"
const PREROLL := 0.3
const TAIL := 0.4
const MIN_SECONDS := 0.3  ## 按住比這短當成誤按
const MAX_SECONDS := 15.0

var recording := false  ## 按住中
var finishing := false  ## 放開了、還在多收尾巴
var ok := false  ## 麥克風有打開
var _capture: AudioEffectCapture
var _mic: AudioStreamPlayer
var _buf := PackedFloat32Array()  ## 單聲道
var _rate := 44100.0
var _t0 := 0
var _stop_at := 0


func _ready() -> void:
	_rate = AudioServer.get_mix_rate()
	var idx := AudioServer.get_bus_index(BUS)
	if idx < 0:
		AudioServer.add_bus()
		idx = AudioServer.bus_count - 1
		AudioServer.set_bus_name(idx, BUS)
		AudioServer.set_bus_mute(idx, true)  # 錄音就好，不要從喇叭放出自己的聲音
		var cap := AudioEffectCapture.new()
		cap.buffer_length = 2.0  # 秒；每幀都會拿走，留寬一點防卡頓
		AudioServer.add_bus_effect(idx, cap)
	for i in AudioServer.get_bus_effect_count(idx):
		if AudioServer.get_bus_effect(idx, i) is AudioEffectCapture:
			_capture = AudioServer.get_bus_effect(idx, i)
	if not ProjectSettings.get_setting("audio/driver/enable_input", false):
		push_warning("audio/driver/enable_input 沒開，錄不到聲音")
		return
	_mic = AudioStreamPlayer.new()
	_mic.stream = AudioStreamMicrophone.new()
	_mic.bus = BUS
	add_child(_mic)
	_mic.play()
	ok = true


func _process(_delta: float) -> void:
	if not ok:
		return
	var n := _capture.get_frames_available()
	if n > 0:
		var frames := _capture.get_buffer(n)
		var start := _buf.size()
		_buf.resize(start + frames.size())
		for i in frames.size():
			_buf[start + i] = (frames[i].x + frames[i].y) * 0.5
	if recording:
		if seconds() > MAX_SECONDS:
			stop()
	elif finishing:
		if Time.get_ticks_msec() >= _stop_at:
			_emit()
	else:
		var keep := int(PREROLL * _rate)
		if _buf.size() > keep * 2:
			_buf = _buf.slice(_buf.size() - keep)


## 開始錄（按下）。回傳 false = 麥克風沒開。
func start() -> bool:
	if not ok:
		return false
	if recording:
		return true
	if finishing:  # 上一句的尾巴還沒收完就又按下：上一句先送出
		_emit()
	var keep := int(PREROLL * _rate)
	if _buf.size() > keep:
		_buf = _buf.slice(_buf.size() - keep)
	recording = true
	_t0 = Time.get_ticks_msec()
	return true


## 放開：再收 TAIL 秒後發出 finished。
func stop() -> void:
	if not recording:
		return
	recording = false
	if (Time.get_ticks_msec() - _t0) / 1000.0 < MIN_SECONDS:
		_buf.clear()
		finished.emit(PackedByteArray())
		return
	finishing = true
	_stop_at = Time.get_ticks_msec() + int(TAIL * 1000)


## 按住了幾秒（HUD 用）。
func seconds() -> float:
	return (Time.get_ticks_msec() - _t0) / 1000.0 if recording else 0.0


func _emit() -> void:
	finishing = false
	var wav := _wav()
	_buf.clear()
	finished.emit(wav)


## 收到的聲音 → 16-bit 單聲道 WAV 檔的位元組。
func _wav() -> PackedByteArray:
	var n := _buf.size()
	var h := PackedByteArray()
	h.resize(44 + n * 2)
	h.encode_u32(0, 0x46464952)  # "RIFF"
	h.encode_u32(4, 36 + n * 2)
	h.encode_u32(8, 0x45564157)  # "WAVE"
	h.encode_u32(12, 0x20746d66)  # "fmt "
	h.encode_u32(16, 16)
	h.encode_u16(20, 1)  # PCM
	h.encode_u16(22, 1)  # 單聲道
	h.encode_u32(24, int(_rate))
	h.encode_u32(28, int(_rate) * 2)
	h.encode_u16(32, 2)
	h.encode_u16(34, 16)
	h.encode_u32(36, 0x61746164)  # "data"
	h.encode_u32(40, n * 2)
	for i in n:
		h.encode_s16(44 + i * 2, int(clampf(_buf[i], -1.0, 1.0) * 32767.0))
	return h
