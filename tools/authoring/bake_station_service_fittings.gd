extends SceneTree

const OUTPUT := "res://assets/models/architecture/arctic_base_rebuild/"
var steel := SurfaceTool.new()
var lenses := SurfaceTool.new()

func _initialize() -> void:
	steel.begin(Mesh.PRIMITIVE_TRIANGLES)
	lenses.begin(Mesh.PRIMITIVE_TRIANGLES)
	var ring := [Vector2(-7.1, -4.8), Vector2(-4.8, -7.1), Vector2(4.8, -7.1), Vector2(7.1, -4.8),
		Vector2(7.1, 4.8), Vector2(4.8, 7.1), Vector2(-4.8, 7.1), Vector2(-7.1, 4.8)]
	for side in ring.size():
		var a: Vector2 = ring[side]
		var b: Vector2 = ring[(side + 1) % ring.size()]
		_rail(a, b, 10.23)
	_rail(Vector2(-35.6, -15.25), Vector2(-30.6, -15.25), -0.23)
	_rail(Vector2(-28.5, -15.25), Vector2(-22.8, -15.25), -0.23)
	_mast(Vector3(-32.8, 6.90, 8.95), Vector3(-5, -4, 9))
	_mast(Vector3(22.7, 7.04, -8.65), Vector3(3, -4, -10))
	assert(ResourceSaver.save(steel.commit(), OUTPUT + "station_service_steel.res", ResourceSaver.FLAG_COMPRESS) == OK)
	assert(ResourceSaver.save(lenses.commit(), OUTPUT + "station_worklight_lenses.res", ResourceSaver.FLAG_COMPRESS) == OK)
	quit()

func _rail(a: Vector2, b: Vector2, level: float) -> void:
	for y: float in [0.51, 1.01]:
		_beam(steel, Vector3(a.x, level + y, a.y), Vector3(b.x, level + y, b.y), 0.045)
	var count := ceili(a.distance_to(b) / 2.2)
	for step in count:
		var point := a.lerp(b, float(step) / count)
		_beam(steel, Vector3(point.x, level - 0.10, point.y), Vector3(point.x, level + 1.04, point.y), 0.065)

func _mast(base: Vector3, aim: Vector3) -> void:
	_box(steel, base + Vector3.UP * 0.20, Vector3(0.52, 0.56, 0.55), Basis.IDENTITY)
	_beam(steel, base, base + Vector3.UP * 3.25, 0.12)
	var head := base + Vector3.UP * 3.18
	var face := Basis.looking_at(aim)
	_box(steel, head + face.z * 0.06, Vector3(1.0, 0.56, 0.28), face)
	for x: float in [-0.31, 0.0, 0.31]:
		for y: float in [-0.13, 0.13]:
			var lamp := head + face * Vector3(x, y, -0.12)
			_box(lenses, lamp, Vector3(0.238, 0.173, 0.060), face)

func _beam(surface: SurfaceTool, a: Vector3, b: Vector3, width: float) -> void:
	var direction := (b - a).normalized()
	var up := Vector3.RIGHT if absf(direction.y) > 0.99 else Vector3.UP
	var cross := direction.cross(up).normalized()
	var frame := Basis(cross, direction, cross.cross(direction))
	_box(surface, (a + b) * 0.5, Vector3(width, a.distance_to(b), width), frame)

func _box(surface: SurfaceTool, center: Vector3, size: Vector3, basis: Basis) -> void:
	var box := BoxMesh.new()
	box.size = size
	surface.append_from(box, 0, Transform3D(basis, center))
