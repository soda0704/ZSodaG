extends RefCounted
## World-space coverage shared by Terrain3D and snow contacts.

const MASK_PATH := "res://assets/environments/snow/route/approach_mask.res"
const BOUNDS := Rect2(-98.0, -10.0, 72.0, 110.0)
const GARAGE_CENTER := -2.5
const GARAGE_JOIN_Z := 19.0
const PORTAL_BACK := -38.15


static func center_x(z: float) -> float:
	var t := clampf((z - 3.0) / 92.0, 0.0, 1.0)
	var original := lerpf(-38.8, -94.0, t) - sin(t * TAU) * 7.5 + sin(t * TAU * 2.0) * 2.1
	# Swing clear of the west wall before turning toward the pad.
	return original - 6.3 * (1.0 - smoothstep(4.0, 17.0, z))


static func sample(point: Vector2) -> Vector4:
	if not BOUNDS.has_point(point):
		return Vector4.ZERO

	var main_slope := (center_x(point.y + 0.1) - center_x(point.y - 0.1)) / 0.2
	var across := (point.x - center_x(point.y)) / sqrt(1.0 + main_slope * main_slope)
	var north_end := smoothstep(1.1, 3.5, point.y)
	var south_end := 1.0 - smoothstep(95.0, 98.0, point.y)
	var main_width := 1.85 + 0.49 * (1.0 - smoothstep(9.0, 23.0, point.y))
	var main := north_end * south_end * (1.0 - smoothstep(main_width - 0.91, main_width, absf(across)))
	var ramp := 1.0 - smoothstep(0.25, 1.0, ((point - Vector2(-93.65, 95.0)) / Vector2(2.4, 2.05)).length())

	var outside := 1.0 - smoothstep(PORTAL_BACK - 0.21, PORTAL_BACK, point.x)
	var clear_of_jambs := smoothstep(39.90, 43.30, -point.x)
	var pedestrian_z := lerpf(3.0, 4.2, smoothstep(41.0, 46.0, -point.x))
	var vestibule := 1.0 - smoothstep(
		lerpf(0.59, 1.32, clear_of_jambs), lerpf(0.88, 2.30, clear_of_jambs),
		absf(point.y - pedestrian_z))
	vestibule *= outside * smoothstep(-49.3, -46.5, point.x)

	var garage := 1.0 - smoothstep(
		lerpf(2.22, 2.70, clear_of_jambs), lerpf(2.77, 3.76, clear_of_jambs),
		absf(point.y - GARAGE_CENTER))
	garage *= outside * smoothstep(-49.8, -45.0, point.x)

	# The ploughed apron runs along the entire west cladding, including the space between portals.
	var edge := 6.4 + 0.65 * sin(point.y * 0.64) + 0.35 * sin(point.y * 1.37)
	var apron := outside * (1.0 - smoothstep(8.15, 9.65, absf(point.y)))
	apron *= 1.0 - smoothstep(edge - 2.3, edge, PORTAL_BACK - point.x)
	var curve := _vehicle_route()
	var along := curve.get_closest_offset(point)
	var center := curve.sample_baked(along)
	var forward := (curve.sample_baked(minf(along + 0.25, curve.get_baked_length())) - curve.sample_baked(maxf(0.0, along - 0.25))).normalized()
	var lateral := (point - center).dot(Vector2(forward.y, -forward.x))
	var track := outside * (1.0 - smoothstep(1.30, 2.65, point.distance_to(center)))
	var coverage := maxf(maxf(main, ramp), maxf(vestibule, maxf(garage, track)))
	# Inside the cold vehicle bay the same terrain is exposed beneath the sled.
	var bay := smoothstep(-38.6, PORTAL_BACK, point.x) * (1.0 - smoothstep(-27.1, -26.15, point.x))
	bay *= smoothstep(-7.95, -7.5, point.y) * (1.0 - smoothstep(0.9, 1.6, point.y))
	var gate := 1.0 - smoothstep(2.55, 3.0, absf(point.y - GARAGE_CENTER))
	var interior := maxf(bay, float(point.x >= PORTAL_BACK - 0.4 and point.x <= PORTAL_BACK) * gate) * lerpf(gate, 1.0, smoothstep(PORTAL_BACK, -36.0, point.x))
	if point.x > PORTAL_BACK:
		lateral = point.y - GARAGE_CENTER
		along = PORTAL_BACK - point.x
	var wheel_wear := maxf(track, interior * (1.0 - smoothstep(-33.0, -28.0, point.x)))
	return Vector4(maxf(maxf(coverage, apron), interior), lateral / 0.92, along, wheel_wear * (1.0 - smoothstep(92.0, 96.0, point.y)))


static var _curve: Curve2D


static func _vehicle_route() -> Curve2D:
	if _curve != null:
		return _curve
	_curve = Curve2D.new()
	_curve.bake_interval = 0.22
	_curve.add_point(Vector2(PORTAL_BACK, GARAGE_CENTER), Vector2.ZERO, Vector2(-9.0, 0.0))
	for z: float in [19.0, 32.0, 46.0, 60.0, 74.0, 86.0, 96.0]:
		var tangent := Vector2((center_x(z + 0.1) - center_x(z - 0.1)) / 0.2, 1.0)
		_curve.add_point(Vector2(center_x(z), z), -tangent * (8.0 if z == 19.0 else 2.8), tangent * 2.8)
	return _curve
