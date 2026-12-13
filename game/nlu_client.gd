class_name NluClient
extends Node
## 把玩家的話送到本機 NLU 服務（nlu/server.py，Laya 編碼器分類模型），拿回 actions。
## 服務沒開、逾時或回傳壞掉時回報失敗（這句就不算）。
## ensure_server()：服務沒開就在背景自動啟動（nix-shell + python nlu/server.py，載入約 20 秒），
## 服務帶著遊戲的 PID，遊戲結束它也跟著結束。輸出寫到 data/nlu_server.log。
##
## 用法：client.parse(text, func(ok: bool, actions: Array, info: Dictionary): ...)
##   actions：[{type: note|cmd|fix|chat|ask|answer, ...}]（note 已轉成 PaceNote）；info 有 ms、clauses、error。
## 語音：client.asr(wav_bytes, func(ok: bool, text: String, info: Dictionary): ...)（按住 V 說話）

const TIMEOUT_MS := 1500  ## 真實時間（不受子彈時間影響）
const START_TIMEOUT_MS := 180000  ## 自動啟動最多等多久（第一次要下載模型會比較久）
const LOG_PATH := "res://data/nlu_server.log"

enum Server { UNKNOWN, CHECKING, STARTING, READY, FAILED }
## 換賽道／重來會重新載入場景，服務狀態要留著
static var server := Server.UNKNOWN
static var server_pid := -1
static var _start_ms := 0
static var server_error := ""

var url := "http://127.0.0.1:8765"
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
var _health_at := 0  ## 下次檢查的時間（啟動中每秒一次）


func _ready() -> void:
	_http = HTTPRequest.new()
	_http.use_threads = true
	add_child(_http)
	_http.request_completed.connect(_on_done)
	_health = HTTPRequest.new()
	_health.timeout = 1.0
	add_child(_health)
	_health.request_completed.connect(_on_health)
	_asr_http = HTTPRequest.new()
	_asr_http.use_threads = true
	_asr_http.timeout = 8.0
	add_child(_asr_http)
	_asr_http.request_completed.connect(_on_asr_done)
	if server == Server.CHECKING:
		server = Server.UNKNOWN  # 上一個場景的檢查沒做完


## 確保服務在跑：先問 /health，沒回應就自動啟動。
func ensure_server() -> void:
	if server in [Server.UNKNOWN, Server.FAILED]:
		server = Server.CHECKING
		_probe()
	elif server == Server.STARTING:
		_health_at = 0


func server_ready() -> bool:
	return server == Server.READY


func status_text() -> String:
	match server:
		Server.CHECKING:
			return "檢查 NLU 服務…"
		Server.STARTING:
			return "⏳ Laya 載入中 %d 秒（好了才能下指令）" % ((Time.get_ticks_msec() - _start_ms) / 1000)
		Server.FAILED:
			return "Laya 啟動失敗：%s（F6 再試）" % server_error
	return ""


func _probe() -> void:
	if _health.get_http_client_status() != HTTPClient.STATUS_DISCONNECTED:
		return
	if _health.request(url + "/health") != OK:
		_on_health(HTTPRequest.RESULT_CANT_CONNECT, 0, PackedStringArray(), PackedByteArray())


func _on_health(result: int, code: int, _h: PackedStringArray, _b: PackedByteArray) -> void:
	if result == HTTPRequest.RESULT_SUCCESS and code == 200:
		server = Server.READY
		return
	if server == Server.CHECKING:
		_start_server()
	elif server == Server.STARTING:
		if server_pid > 0 and not OS.is_process_running(server_pid):
			_fail("服務程式結束了，看 data/nlu_server.log")
		elif Time.get_ticks_msec() - _start_ms > START_TIMEOUT_MS:
			_fail("等了 %d 秒還沒好，看 data/nlu_server.log" % (START_TIMEOUT_MS / 1000))


func _start_server() -> void:
	var dir := ProjectSettings.globalize_path("res://")
	var log_path := ProjectSettings.globalize_path(LOG_PATH)
	var cmd := "cd '%s' && exec nix-shell --run 'exec python nlu/server.py --parent-pid %d' > '%s' 2>&1" % [
		dir, OS.get_process_id(), log_path]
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
	if server_pid > 0 and OS.is_process_running(server_pid):
		OS.kill(server_pid)
	server_pid = -1


func busy() -> bool:
	return _busy or _asr_busy or not _queue.is_empty()


## 語音辨識：WAV 檔的位元組 → 台灣繁體文字（服務端：Qwen3-ASR + OpenCC）。
func asr(wav: PackedByteArray, cb: Callable) -> void:
	if not server_ready():
		ensure_server()
		cb.call(false, "", {"error": "語音要等 NLU 服務：" + (status_text() if server != Server.UNKNOWN else "還沒開")})
		return
	if _asr_busy:
		cb.call(false, "", {"error": "上一句還在辨識"})
		return
	_asr_busy = true
	_asr_cb = cb
	_asr_t0 = Time.get_ticks_msec()
	var err := _asr_http.request(url + "/asr", ["Content-Type: application/json"], HTTPClient.METHOD_POST,
		JSON.stringify({"wav_b64": Marshalls.raw_to_base64(wav)}))
	if err != OK:
		_asr_busy = false
		cb.call(false, "", {"error": "連不上 NLU 服務（%s）" % error_string(err)})


func _on_asr_done(result: int, code: int, _h: PackedStringArray, body: PackedByteArray) -> void:
	_asr_busy = false
	var rtt := Time.get_ticks_msec() - _asr_t0
	var d = JSON.parse_string(body.get_string_from_utf8()) if result == HTTPRequest.RESULT_SUCCESS else null
	if result == HTTPRequest.RESULT_CANT_CONNECT:
		server = Server.UNKNOWN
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
	if server == Server.STARTING and Time.get_ticks_msec() >= _health_at:
		_health_at = Time.get_ticks_msec() + 1000
		_probe()
	if _busy and Time.get_ticks_msec() - _t0 > TIMEOUT_MS:
		_http.cancel_request()
		_finish(false, [], {"error": "NLU 服務逾時（> %d ms）" % TIMEOUT_MS})


func _on_done(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	if not _busy:
		return
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		if result == HTTPRequest.RESULT_CANT_CONNECT:
			server = Server.UNKNOWN  # 服務不見了：下一句會重新檢查／啟動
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
