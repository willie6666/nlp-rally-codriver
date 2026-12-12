class_name ControlSpec
extends RefCounted
## 讀取 shared/control_spec.json（Godot 與 Python 共用的控制規格）。

const PATH := "res://shared/control_spec.json"

static var _data: Dictionary = {}


static func data() -> Dictionary:
	if _data.is_empty():
		var text := FileAccess.get_file_as_string(PATH)
		var parsed = JSON.parse_string(text)
		assert(parsed is Dictionary, "無法解析 " + PATH)
		_data = parsed
	return _data


static func throttle_levels() -> Array:
	return data()["throttle_levels"]


static func throttle_ids() -> Array:
	return throttle_levels().map(func(l): return l["id"])


static func throttle_level(id: String) -> Dictionary:
	for l in throttle_levels():
		if l["id"] == id:
			return l
	push_error("未知油門等級 " + id)
	return {}


static func steer_max() -> int:
	return int(data()["steer_levels"]["max"])


## 方向等級 → 目標曲率（1/m），正 = 往右。
static func steer_curvature(level: int) -> float:
	var radii: Array = data()["steer_levels"]["radii_m"]
	var r := float(radii[mini(absi(level), radii.size() - 1)])
	return 0.0 if r <= 0.0 else signf(level) / r


static func nudge_seconds() -> float:
	return float(data()["steer_levels"]["nudge_seconds"])


static func options(task: String) -> Array:
	return data()["tasks"][task]["options"]


static func option_ids(task: String) -> Array:
	return options(task).map(func(o): return o["id"])


static func option(task: String, id: String) -> Dictionary:
	for o in options(task):
		if o["id"] == id:
			return o
	push_error("未知選項 %s/%s" % [task, id])
	return {}


static func prev_placeholder() -> String:
	return data()["state_text"]["prev_placeholder"]
