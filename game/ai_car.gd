class_name AiCar
extends RefCounted
## 其他參賽車（電腦開）：沿著賽道中心線加上自己的車線偏移開，速度比玩家的車手保守。
## 前面有車擋住就跟車；卡住就被推回路上。

var car: CarSim
var lane := 0.0  ## 偏離中心線（公尺，右為正）
var pace := 0.75  ## 過彎用掉多少抓地（0..1）
var v_cap := 38.0  ## 最高速 m/s
var color := Color(0.2, 0.5, 0.95)
var _stuck := 0.0


func _init(t: Track, start_dist: float, lane_m: float, pace_f: float, vmax: float, col: Color) -> void:
	car = CarSim.new(t)
	car.auto_drive = true
	var i := int(start_dist / t.ds) % t.n
	car.set_pose(t.pts[i] + t.right(i) * lane_m, t.yaws[i], 0.0)
	lane = lane_m
	pace = pace_f
	v_cap = vmax
	color = col


func step(_dt: float, all_cars: Array) -> void:
	var t := car.track
	var v := maxf(car.speed, 0.0)
	# 方向：pure pursuit 追（中心線 + 車線偏移）
	var ld := clampf(0.4 * v + 5.0, 6.0, 25.0)
	var i := (car.idx + int(ld / t.ds)) % t.n
	var rel := t.pts[i] + t.right(i) * lane - car.pos
	var f := car.forward()
	var k := clampf(2.0 * rel.dot(Vector2(-f.y, f.x)) / maxf(rel.length_squared(), 1.0), -0.15, 0.15)
	var ll := CarSim.K_A + CarSim.K_B
	car.cmd_steer = -atan(ll * k) + 0.45 * (-k * v - car.yaw_rate)
	# 速度：看前面 150 m 的彎
	var vt := v_cap
	var a_lat := 16.0 * pace
	for d in range(0, 150, 3):
		var r := t.radius_at((car.idx + int(d / t.ds)) % t.n)
		vt = minf(vt, sqrt(a_lat * r + 2.0 * 11.0 * maxf(d - 3.0, 0.0)))
	# 跟車
	for o in all_cars:
		if o == car:
			continue
		var oc: CarSim = o
		var rr := oc.pos - car.pos
		var ahead := rr.dot(f)
		if ahead > 0.0 and ahead < 40.0 and absf(rr.dot(car.left())) < 2.4:
			var gap := ahead - 4.2 - 5.0
			var vo := maxf(oc.vel.dot(f), 0.0)
			vt = minf(vt, sqrt(vo * vo + 2.0 * 10.0 * gap) if gap > 0.0 else vo * 0.85)
	var err := vt - car.speed
	car.cmd_throttle = clampf(err * 0.6, 0.0, 1.0)
	car.cmd_brake = clampf(-err * 0.35, 0.0, 1.0)
	# 卡住（撞牆後停住）就推回路上
	_stuck = _stuck + _dt if car.speed < 0.5 and vt > 2.0 else 0.0
	if _stuck > 2.0:
		_stuck = 0.0
		car.set_pose(t.pts[car.idx] + t.right(car.idx) * lane, t.yaws[car.idx], 0.0)


func clone() -> AiCar:
	var a := AiCar.new(car.track, 0.0, lane, pace, v_cap, color)
	RaceWorld.copy_car(car, a.car)
	a._stuck = _stuck
	return a
