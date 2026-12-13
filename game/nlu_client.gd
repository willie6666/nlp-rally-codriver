class_name NluClient
extends Node
## 文字送到 Laya；錄音送到 Qwen，辨識結果再由遊戲走相同的文字流程。
## 未指定 Laya 網址才會自動啟動本機服務，遊戲結束它也跟著結束。
## 用法：client.parse(text, func(ok: bool, actions: Array, info: Dictionary): ...)
## 語音：client.asr(wav_bytes, func(ok: bool, text: String, info: Dictionary): ...)

signal laya_ready

const LOCAL_URL := "http://127.0.0.1:8765"
const TIMEOUT_MS := 1500  ## 真實時間（不受子彈時間影響）
const START_TIMEOUT_MS := 180000  ## 自動啟動最多等多久（第一次要下載模型會比較久）
const RETRY_MS := 3000
const LOG_PATH := "res://data/nlu_server.log"

enum Server { UNKNOWN, CHECKING, STARTING, READY, FAILED }
## 換賽道／重來時保留本機服務的 PID，連線則重新檢查。
static var server_pid := -1
static var _start_ms := 0

var url: String
var asr_url: String
var _auto_start: bool
var server := Server.UNKNOWN
var server_error := ""
var _http: HTTPRequest
var _busy := false
var _t0 := 0
var _cb: Callable
var _queue: Array = []  ## 前一句還沒回來時先排隊
var _health: HTTPRequest
var _asr_http: HTTPRequest
var _asr_busy := false
var _asr_cb: Callable
var _asr_t0 := 0
var _health_at := 0
var _asr_health: HTTPRequest
var _asr_health_at := 0
var _asr_error := "檢查語音服務中…"


func _init(nlu_url := "", voice_url := "") -> void:
	_auto_start = nlu_url.strip_edges().is_empty()
	url = LOCAL_URL if _auto_start else nlu_url.strip_edges().trim_suffix("/")
	asr_url = url if voice_url.strip_edges().is_empty() else voice_url.strip_edges().trim_suffix("/")


func _ready() -> void:
	_http = HTTPRequest.new()
	_http.use_threads = true
	add_child(_http)
	_http.request_completed.connect(_on_done)
	_health = _make_health(false)
	if asr_url != url:
		_asr_health = _make_health(true)
	_asr_http = HTTPRequest.new()
	_asr_http.use_threads = true
	_asr_http.timeout = 8.0
	add_child(_asr_http)
	_asr_http.request_completed.connect(_on_asr_done)


func _make_health(voice_only: bool) -> HTTPRequest:
	var req := HTTPRequest.new()
	req.timeout = 2.0
	add_child(req)
	req.request_completed.connect(_on_health.bind(voice_only))
	return req


func ensure_server() -> void:
	if server in [Server.UNKNOWN, Server.FAILED]:
		server = Server.CHECKING
		_probe(false)
	elif server == Server.STARTING:
		_health_at = 0
	elif server_ready() and _asr_health == null and not _asr_error.is_empty():
		_probe(false)
	if _asr_health != null and not _asr_error.is_empty():
		_probe(true)


func server_ready() -> bool:
	return server == Server.READY


func status_text() -> String:
	match server:
		Server.CHECKING:
			return "檢查 Laya 服務…"
		Server.STARTING:
			return "⏳ Laya 載入中 %d 秒（好了才能下指令）" % ((Time.get_ticks_msec() - _start_ms) / 1000)
		Server.FAILED:
			return "Laya：%s（F6 再試）" % server_error
		Server.READY:
			return _asr_error
	return ""


func _probe(voice_only: bool) -> void:
	var req := _asr_health if voice_only else _health
	var base := asr_url if voice_only else url
	if req.get_http_client_status() != HTTPClient.STATUS_DISCONNECTED:
		return
	if voice_only:
		_asr_health_at = Time.get_ticks_msec() + RETRY_MS
	else:
		_health_at = Time.get_ticks_msec() + (1000 if _auto_start else RETRY_MS)
	if req.request(base + "/health") != OK:
		_on_health(HTTPRequest.RESULT_REQUEST_FAILED, 0, PackedStringArray(), PackedByteArray(), voice_only)


func _on_health(result: int, code: int, _h: PackedStringArray, body: PackedByteArray, voice_only: bool) -> void:
	var data = JSON.parse_string(body.get_string_from_utf8()) if code == 200 else null
	var ok: bool = result == HTTPRequest.RESULT_SUCCESS and data is Dictionary and data.get("ok") == true
	if voice_only or _asr_health == null:
		if not ok:
			_asr_error = "語音連不上 %s（仍可打字）" % asr_url
		elif not data.get("asr"):
			_asr_error = "此服務未載入語音辨識（仍可打字）"
		else:
			_asr_error = ""
	if voice_only:
		return  # 語音服務的狀態不能影響打字
	if ok and data.get("ckpt"):
		server = Server.READY
		server_error = ""
		laya_ready.emit()
	elif code != 0:
		_fail("%s 未提供 Laya 解析" % url)
	elif not _auto_start:
		_fail("連不上 %s" % url)
	elif server != Server.STARTING and (server_pid <= 0 or not OS.is_process_running(server_pid)):
		_start_server()
	else:
		server = Server.STARTING
		if not OS.is_process_running(server_pid):
			_fail("服務程式結束了，看 data/nlu_server.log")
		elif Time.get_ticks_msec() - _start_ms > START_TIMEOUT_MS:
			_fail("等了 %d 秒還沒好，看 data/nlu_server.log" % (START_TIMEOUT_MS / 1000))


func _start_server() -> void:
	var dir := ProjectSettings.globalize_path("res://")
	var log_path := ProjectSettings.globalize_path(LOG_PATH)
	var mode := " --no-asr" if _asr_health != null else ""
	var cmd := "cd '%s' && exec nix-shell --run 'exec python nlu/server.py%s --parent-pid %d' > '%s' 2>&1" % [
		dir, mode, OS.get_process_id(), log_path]
	server_pid = OS.create_process("bash", ["-c", cmd])
	if server_pid <= 0:
		_fail("沒辦法執行 bash／nix-shell")
		return
	server = Server.STARTING
	_start_ms = Time.get_ticks_msec()
	_health_at = Time.get_ticks_msec() + 1000


func _fail(msg: String) -> void:
	server = Server.FAILED
	server_error = msg
	if not _auto_start:
		return
	if server_pid > 0 and OS.is_process_running(server_pid):
		OS.kill(server_pid)
	server_pid = -1


func busy() -> bool:
	return _busy or _asr_busy or not _queue.is_empty()


## 語音辨識：WAV 檔的位元組 → 台灣繁體文字（服務端：Qwen3-ASR + OpenCC）。
func asr(wav: PackedByteArray, cb: Callable) -> void:
	if not server_ready() or not _asr_error.is_empty():
		ensure_server()
		cb.call(false, "", {"error": status_text()})
		return
	if _asr_busy:
		cb.call(false, "", {"error": "上一句還在辨識"})
		return
	_asr_busy = true
	_asr_cb = cb
	_asr_t0 = Time.get_ticks_msec()
	var err := _asr_http.request(asr_url + "/asr", ["Content-Type: application/json"], HTTPClient.METHOD_POST,
		JSON.stringify({"wav_b64": Marshalls.raw_to_base64(wav)}))
	if err != OK:
		_asr_busy = false
		cb.call(false, "", {"error": "連不上語音服務（%s）" % error_string(err)})


func _on_asr_done(result: int, code: int, _h: PackedStringArray, body: PackedByteArray) -> void:
	_asr_busy = false
	var rtt := Time.get_ticks_msec() - _asr_t0
	var d = JSON.parse_string(body.get_string_from_utf8()) if result == HTTPRequest.RESULT_SUCCESS else null
	if result != HTTPRequest.RESULT_SUCCESS or code == 503:
		_asr_error = "語音服務未就緒（仍可打字）"
		ensure_server()
	if code == 200 and d is Dictionary and d.has("text"):
		_asr_cb.call(true, str(d["text"]), {"ms": d.get("ms", 0), "raw": d.get("raw", ""), "rtt": rtt})
	else:
		var msg: String = d.get("error", "HTTP %d" % code) if d is Dictionary else "語音辨識失敗（%d）" % result
		_asr_cb.call(false, "", {"error": msg, "rtt": rtt})


## asked = 車手剛問的（"dir"／"dist"，沒有就 ""），模型會判斷這句是回答還是新的指令。
func parse(text: String, cb: Callable, asked := "", history := []) -> void:
	if not server_ready():
		ensure_server()
		cb.call(false, [], {"error": status_text() if server != Server.UNKNOWN else "NLU 服務沒開", "ms": 0})
		return
	_queue.append([text, cb, asked, history])
	_next()


func _next() -> void:
	if _busy or _queue.is_empty():
		return
	var item: Array = _queue.pop_front()
	_cb = item[1]
	_busy = true
	_t0 = Time.get_ticks_msec()
	var err := _http.request(url + "/parse", ["Content-Type: application/json"], HTTPClient.METHOD_POST,
		JSON.stringify({"text": item[0], "asked": item[2] if not item[2].is_empty() else null, "history": item[3]}))
	if err != OK:
		_finish(false, [], {"error": "連不上 NLU 服務（%s）" % error_string(err)})


func _process(_delta: float) -> void:
	var now := Time.get_ticks_msec()
	if now >= _health_at and (server == Server.STARTING or (server == Server.FAILED and not _auto_start)):
		_probe(false)
	if _asr_health != null and not _asr_error.is_empty() and now >= _asr_health_at:
		_probe(true)
	if _busy and now - _t0 > TIMEOUT_MS:
		_http.cancel_request()
		_finish(false, [], {"error": "NLU 服務逾時（> %d ms）" % TIMEOUT_MS})


func _on_done(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	if not _busy:
		return
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		if result != HTTPRequest.RESULT_SUCCESS or code == 503:
			server = Server.UNKNOWN
			ensure_server()
		_finish(false, [], {"error": "NLU 服務沒回應（result %d, HTTP %d）" % [result, code]})
		return
	var d = JSON.parse_string(body.get_string_from_utf8())
	if typeof(d) != TYPE_DICTIONARY or not d.has("actions"):
		_finish(false, [], {"error": "NLU 回傳格式不對"})
		return
	var acts := []
	for a in d["actions"]:
		var x: Dictionary = a
		if x.get("type") == "note":
			x["note"] = PaceNote.from_dict(x["note"])
		acts.append(x)
	_finish(true, acts, {"ms": Time.get_ticks_msec() - _t0, "model_ms": d.get("ms", 0), "clauses": d.get("clauses", [])})


func _finish(ok: bool, acts: Array, info: Dictionary) -> void:
	_busy = false
	var cb := _cb
	_cb = Callable()
	if not ok:
		info["ms"] = Time.get_ticks_msec() - _t0
	cb.call(ok, acts, info)
	_next()
