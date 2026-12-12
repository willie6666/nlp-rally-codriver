class_name TrackView
extends Node3D
## 依 Track 幾何產生賽道畫面：草地、路面、路肩、牆、中線、起終點線。


static func _mat(color: Color, unshaded := false) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	if unshaded:
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	return m


func build(track: Track) -> void:
	# 草地
	var ground := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	var lo := Vector2(INF, INF)
	var hi := -lo
	for p in track.pts:
		lo = lo.min(p)
		hi = hi.max(p)
	var c := (lo + hi) * 0.5
	plane.size = (hi - lo) + Vector2(600, 600)
	ground.mesh = plane
	ground.position = Vector3(c.x, -0.05, c.y)
	ground.material_override = _mat(Color(0.33, 0.55, 0.30))
	add_child(ground)

	var hw := track.half_width
	var cw := track.half_width + track.curb_width
	_add_strip(track, -hw, hw, 0.0, Color(0.22, 0.22, 0.24))  # 路面
	_add_curbs(track, -cw, -hw)
	_add_curbs(track, hw, cw)
	_add_wall(track, -1.0)
	_add_wall(track, 1.0)
	_add_dashes(track)
	_add_start_line(track)


func _v3(p: Vector2, y: float) -> Vector3:
	return Vector3(p.x, y, p.y)


## 沿賽道、在橫向位置 a..b 之間鋪一條帶狀網格。
func _add_strip(track: Track, a: float, b: float, y: float, color: Color) -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in track.n:
		var j := (i + 1) % track.n
		var pa := track.pts[i] + track.right(i) * a
		var pb := track.pts[i] + track.right(i) * b
		var qa := track.pts[j] + track.right(j) * a
		var qb := track.pts[j] + track.right(j) * b
		for v in [pa, pb, qb, pa, qb, qa]:
			st.set_normal(Vector3.UP)
			st.add_vertex(_v3(v, y))
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = _mat(color)
	add_child(mi)


## 紅白相間路肩（每 4 m 換色）。
func _add_curbs(track: Track, a: float, b: float) -> void:
	var red := SurfaceTool.new()
	var white := SurfaceTool.new()
	red.begin(Mesh.PRIMITIVE_TRIANGLES)
	white.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in track.n:
		var j := (i + 1) % track.n
		var st := red if int(i * track.ds / 4.0) % 2 == 0 else white
		var pa := track.pts[i] + track.right(i) * a
		var pb := track.pts[i] + track.right(i) * b
		var qa := track.pts[j] + track.right(j) * a
		var qb := track.pts[j] + track.right(j) * b
		for v in [pa, pb, qb, pa, qb, qa]:
			st.set_normal(Vector3.UP)
			st.add_vertex(_v3(v, 0.01))
	for pair in [[red, Color(0.8, 0.15, 0.12)], [white, Color(0.92, 0.92, 0.92)]]:
		var mi := MeshInstance3D.new()
		mi.mesh = pair[0].commit()
		mi.material_override = _mat(pair[1])
		add_child(mi)


## 牆：沿 track.wall_at() 的位置，厚 0.4 m、高 1.2 m 的輪胎牆（黑黃相間）。
func _add_wall(track: Track, side: float) -> void:
	var h := 1.2
	var sts := [SurfaceTool.new(), SurfaceTool.new()]
	for st in sts:
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in track.n:
		var j := (i + 1) % track.n
		var ra := track.right(i) * side
		var rb := track.right(j) * side
		var wa := track.wall_at(i, side)
		var wb := track.wall_at(j, side)
		var pa := track.pts[i] + ra * wa
		var pb := track.pts[i] + ra * (wa + 0.4)
		var qa := track.pts[j] + rb * wb
		var qb := track.pts[j] + rb * (wb + 0.4)
		var st: SurfaceTool = sts[int(i * track.ds / 3.0) % 2]
		for face in [[pa, qa, -ra], [pb, qb, ra]]:
			var p0: Vector2 = face[0]
			var p1: Vector2 = face[1]
			var nrm: Vector2 = face[2]
			for v in [_v3(p0, 0), _v3(p0, h), _v3(p1, h), _v3(p0, 0), _v3(p1, h), _v3(p1, 0)]:
				st.set_normal(Vector3(nrm.x, 0, nrm.y))
				st.add_vertex(v)
		for v in [pa, pb, qb, pa, qb, qa]:
			st.set_normal(Vector3.UP)
			st.add_vertex(_v3(v, h))
	for k in 2:
		var mi := MeshInstance3D.new()
		mi.mesh = sts[k].commit()
		mi.material_override = _mat(Color(0.18, 0.18, 0.2) if k == 0 else Color(0.95, 0.78, 0.1))
		add_child(mi)


## 中線虛線：每 10 m 畫 4 m。
func _add_dashes(track: Track) -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in track.n:
		if fmod(i * track.ds, 10.0) >= 4.0:
			continue
		var j := (i + 1) % track.n
		var pa := track.pts[i] - track.right(i) * 0.15
		var pb := track.pts[i] + track.right(i) * 0.15
		var qa := track.pts[j] - track.right(j) * 0.15
		var qb := track.pts[j] + track.right(j) * 0.15
		for v in [pa, pb, qb, pa, qb, qa]:
			st.set_normal(Vector3.UP)
			st.add_vertex(_v3(v, 0.02))
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = _mat(Color(0.95, 0.95, 0.85))
	add_child(mi)


## 起終點線：黑白格。
func _add_start_line(track: Track) -> void:
	var r := track.right(0)
	var t := track.tangents[0]
	var cells := 16
	var w := track.half_width * 2.0 / cells
	for row in 2:
		for c in cells:
			var box := MeshInstance3D.new()
			var pm := PlaneMesh.new()
			pm.size = Vector2(w, w)
			box.mesh = pm
			var center := track.pts[0] + r * (-track.half_width + w * (c + 0.5)) + t * (w * (row - 0.5))
			box.position = _v3(center, 0.03)
			box.rotation.y = track.yaws[0]
			box.material_override = _mat(Color.WHITE if (c + row) % 2 == 0 else Color(0.05, 0.05, 0.05))
			add_child(box)
