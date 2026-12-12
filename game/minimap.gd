class_name Minimap
extends Control
## 小地圖（北方朝上）：整條賽道、每個彎報了什麼、車子位置、預定路線。
##   白色彎道 = 還沒報；青色 = 已報（旁邊寫報的內容）；紅點 = 預測會撞的位置

const PAD := 10.0

var track: Track
var driver: Driver
var predicted := PackedVector2Array()
var predicted_crash := -1
var ai_predicted: Array = []
var ai_cars: Array = []  ## AiCar

var _lo := Vector2.ZERO
var _scale := 1.0
var _offset := Vector2.ZERO


func setup(t: Track, d: Driver) -> void:
	track = t
	driver = d
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_lo = Vector2(INF, INF)
	var hi := -_lo
	for p in track.pts:
		_lo = _lo.min(p)
		hi = hi.max(p)
	var ext := hi - _lo
	var avail := size - Vector2(PAD, PAD) * 2.0
	_scale = minf(avail.x / ext.x, avail.y / ext.y)
	_offset = Vector2(PAD, PAD) + (avail - ext * _scale) * 0.5


func _to_map(p: Vector2) -> Vector2:
	return _offset + (p - _lo) * _scale


func _draw() -> void:
	if track == null:
		return
	draw_rect(Rect2(Vector2.ZERO, size), Color(0, 0, 0, 0.55))
	var line := PackedVector2Array()
	for i in range(0, track.n, 4):
		line.append(_to_map(track.pts[i]))
	line.append(line[0])
	draw_polyline(line, Color(0.55, 0.55, 0.6), 4.0, true)

	var font := get_theme_font("font", "Label")
	# 指令開始的位置
	for m in driver.maneuver_starts():
		var p := _to_map(m["pos"])
		draw_circle(p, 3.0, Color(1.0, 0.9, 0.3))
		draw_string(font, p + Vector2(5, 4), m["text"], HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color(1.0, 0.95, 0.6))

	if predicted.size() >= 2:
		var pl := PackedVector2Array()
		for p in predicted:
			pl.append(_to_map(p))
		draw_polyline(pl, Color(0.3, 0.85, 1.0, 0.9), 2.0, true)
		if predicted_crash >= 0:
			draw_circle(pl[-1], 4.0, Color(1, 0.2, 0.15))

	for k in ai_cars.size():
		var a: AiCar = ai_cars[k]
		draw_circle(_to_map(a.car.pos), 4.0, a.color)
	var car := driver.car
	var cp := _to_map(car.pos)
	var f := car.forward()
	var lf := car.left()
	var tri := PackedVector2Array([cp + f * 8.0, cp - f * 5.0 + lf * 5.0, cp - f * 5.0 - lf * 5.0])
	draw_colored_polygon(tri, Color(1.0, 0.3, 0.2))
	# 起點
	draw_circle(_to_map(track.pts[0]), 3.0, Color.WHITE)
