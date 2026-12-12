class_name NluClient
extends Node
## 把玩家的話送到本機 NLU 服務（nlu/server.py，Laya 編碼器分類模型），拿回 actions。
## 服務沒開、逾時或回傳壞掉時回報失敗，由呼叫端改用規則解析器。
##
## 用法：client.parse(text, func(ok: bool, actions: Array, info: Dictionary): ...)
##   actions 和 NoteParser.parse() 同格式（note 已轉成 PaceNote）；info 有 ms、clauses、error。

const TIMEOUT_MS := 1500  ## 真實時間（不受子彈時間影響）

var url := "http://127.0.0.1:8765"
var _http: HTTPRequest
var _busy := false
var _t0 := 0
var _cb: Callable
var _queue: Array = []  ## 前一句還沒回來時先排隊


func _ready() -> void:
	_http = HTTPRequest.new()
	_http.use_threads = true
	add_child(_http)
	_http.request_completed.connect(_on_done)


func busy() -> bool:
	return _busy or not _queue.is_empty()


func parse(text: String, cb: Callable) -> void:
	_queue.append([text, cb])
	_next()


func _next() -> void:
	if _busy or _queue.is_empty():
		return
	var item: Array = _queue.pop_front()
	_cb = item[1]
	_busy = true
	_t0 = Time.get_ticks_msec()
	var err := _http.request(url + "/parse", ["Content-Type: application/json"], HTTPClient.METHOD_POST,
		JSON.stringify({"text": item[0]}))
	if err != OK:
		_finish(false, [], {"error": "連不上 NLU 服務（%s）" % error_string(err)})


func _process(_delta: float) -> void:
	if _busy and Time.get_ticks_msec() - _t0 > TIMEOUT_MS:
		_http.cancel_request()
		_finish(false, [], {"error": "NLU 服務逾時（> %d ms）" % TIMEOUT_MS})


func _on_done(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	if not _busy:
		return
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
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
