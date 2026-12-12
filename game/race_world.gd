class_name RaceWorld
extends RefCounted
## 一場比賽的全部狀態：玩家的車 + 車手、其他 AI 車、車和車的碰撞。
## 畫面（rally.gd）與基準測試都用這個；predict() 複製一份往前模擬，畫預定路線。

const CAR_R := 1.6  ## 碰撞用的車子半徑
const RESTITUTION := 0.3

var track: Track
var car: CarSim
var driver: Driver
var ais: Array[AiCar] = []


func _init(t: Track, n_ai := 3, with_driver := true) -> void:
	track = t
	car = CarSim.new(t)
	if with_driver:
		driver = Driver.new(car)
	var lanes := [-3.0, 3.0, 0.0, -3.0, 3.0]
	var cols := [Color(0.2, 0.5, 0.95), Color(0.95, 0.75, 0.15), Color(0.3, 0.8, 0.35), Color(0.7, 0.3, 0.9), Color(0.9, 0.9, 0.9)]
	for k in n_ai:
		ais.append(AiCar.new(t, 70.0 + 110.0 * k, lanes[k % lanes.size()], 0.72 + 0.04 * k, 34.0 + 3.0 * k, cols[k % cols.size()]))
	_link()


func _link() -> void:
	if driver != null:
		driver.others = ais.map(func(a): return a.car)


func all_cars() -> Array:
	var out: Array = [car]
	for a in ais:
		out.append(a.car)
	return out


func step(dt: float) -> void:
	var cars := all_cars()
	driver.step(dt)
	for a in ais:
		a.step(dt, cars)
	for c in cars:
		c.step(dt)
	_collide(cars)


## 車和車：圓形碰撞，推開、交換法向速度（同質量）。
func _collide(cars: Array) -> void:
	for i in cars.size():
		for j in range(i + 1, cars.size()):
			var a: CarSim = cars[i]
			var b: CarSim = cars[j]
			var d := b.pos - a.pos
			var dist := d.length()
			if dist >= CAR_R * 2.0 or dist < 0.001:
				continue
			var nrm := d / dist
			var push := (CAR_R * 2.0 - dist) * 0.5
			a.pos -= nrm * push
			b.pos += nrm * push
			var rel := (b.vel - a.vel).dot(nrm)
			if rel < 0.0:
				var jj := -(1.0 + RESTITUTION) * rel * 0.5
				a.vel -= nrm * jj
				b.vel += nrm * jj
				a.speed = a.vel.dot(a.forward())
				b.speed = b.vel.dot(b.forward())
				if i == 0 and driver != null and -rel > 2.0:
					driver.on_car_hit(-rel)


static func copy_car(src: CarSim, dst: CarSim) -> void:
	for p in ["pos", "yaw", "speed", "idx", "lateral", "time", "bumps", "last_bump_time",
			"vel", "yaw_rate", "delta_f", "on_grass", "touching_wall", "_fyr_last", "lap", "lap_running",
			"lap_start", "progress", "cmd_steer", "cmd_throttle", "cmd_brake"]:
		dst.set(p, src.get(p))


func clone() -> RaceWorld:
	var w := RaceWorld.new(track, 0, false)
	copy_car(car, w.car)
	w.car.auto_drive = true
	for a in ais:
		w.ais.append(a.clone())
	w.driver = driver.clone_onto(w.car, w.ais.map(func(x): return x.car))
	return w


## 照目前的路書往前模擬 seconds 秒。回傳 {points, crash（撞車的點的索引，-1 = 沒撞）, ais（各 AI 車的軌跡）}。
func predict(seconds: float, dt := 1.0 / 30.0) -> Dictionary:
	var w := clone()
	var pts := PackedVector2Array([w.car.pos])
	var ai_pts: Array = []
	for a in w.ais:
		ai_pts.append(PackedVector2Array([a.car.pos]))
	var crash := -1
	var b0 := w.car.bumps
	for k in int(seconds / dt):
		w.step(dt)
		if k % 2 == 1:
			pts.append(w.car.pos)
			for q in w.ais.size():
				ai_pts[q].append(w.ais[q].car.pos)
		if w.car.bumps > b0:
			pts.append(w.car.pos)
			crash = pts.size() - 1
			break
	return {"points": pts, "crash": crash, "ais": ai_pts}
