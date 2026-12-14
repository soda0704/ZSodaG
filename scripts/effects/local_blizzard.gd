extends Node3D
## One local snow field with spatial fog; WorldLighting owns camera Environment.
const MAX_FOG_LIGHTS := 20
const FOG_LIGHT_DISTANCE := 148.0
const REFERENCE_SKY_ENERGY := 0.48

@export var enabled := true
@export_range(8.0, 40.0) var calm_visibility := 22.8
@export_range(5.0, 25.0) var gust_visibility := 12.54
@export var fog_color := Color(0.755, 0.806, 0.865)
@export_range(4.0, 60.0) var gust_period := 18.0
@export_range(0.0, 0.8) var cloud_shadow_strength := 0.52
var gust := 0.0
var outside_weight := 0.0
var _elapsed := 0.0
var _drift_phase := 0.0
var _ground_height := -1000.0
var _ground_poll := 0.0
var _lamp_visibility := {}
var _wind_material: ShaderMaterial
var _cloud_material: ShaderMaterial
var _cloud_quad: MeshInstance3D
var _cloud_wind: Vector2
var _storm_cloud_weight := 0.0
var _last_cloud_weight := -1.0
var _last_fog_color := Color(-1.0, -1.0, -1.0, -1.0)
var _last_sun_direction := Vector3.INF
var _last_weather_light := Vector4.INF
var _camera: Camera3D
var _pedestrian_portal: AcousticPortal
var _last_position := Vector3.ZERO
@onready var flakes: GPUParticles3D = $Flakes
@onready var snow_material: ShaderMaterial = flakes.draw_pass_1.material
var fog_material: ShaderMaterial
var fog_quad: MeshInstance3D

func _ready() -> void:
	add_to_group("local_blizzard")
	# Mutable opacity and speed belong to this world instance only.
	flakes.draw_pass_1 = flakes.draw_pass_1.duplicate()
	flakes.draw_pass_1.material = snow_material.duplicate()
	snow_material = flakes.draw_pass_1.material
	_wind_material = flakes.process_material.duplicate() as ShaderMaterial
	flakes.process_material = _wind_material
	# Weather covers ordinary transparent surfaces too; local flakes draw last.
	snow_material.render_priority = 127
	var base := get_parent().get_parent() as Node3D
	fog_material = ShaderMaterial.new()
	fog_material.render_priority = 126
	fog_material.shader = preload("res://assets/shaders/exterior_blizzard.gdshader")
	# Current upper-floor footprint, in base-local coordinates; both passes share it.
	var room_min := PackedVector3Array([Vector3(-38.15,-3,-10.1),Vector3(-9.4,-3,-9.3),Vector3(9.85,-3,-10.1),Vector3(-10.1,-3,-27.55),Vector3(-10.1,-3,9.85),Vector3(-10.55,-3,-2.72),Vector3(7.65,-3,-2.72),Vector3(-2.72,-3,-10.55),Vector3(-2.72,-3,7.65)])
	var room_max := PackedVector3Array([Vector3(-9.85,6.45,10.1),Vector3(9.3,9.05,9.3),Vector3(35.55,6.45,10.1),Vector3(10.1,6.45,-9.85),Vector3(10.1,6.45,27.55),Vector3(-7.65,8.95,2.72),Vector3(10.55,8.95,2.72),Vector3(2.72,8.95,-7.65),Vector3(2.72,8.95,10.55)])
	var lower := room_min[0]
	var upper := room_max[0]
	for index in range(1, room_min.size()):
		lower = lower.min(room_min[index])
		upper = upper.max(room_max[index])
	for material: ShaderMaterial in [fog_material, snow_material]:
		material.set_shader_parameter("clear_min", room_min)
		material.set_shader_parameter("clear_max", room_max)
		material.set_shader_parameter("clear_bounds_min", lower)
		material.set_shader_parameter("clear_bounds_max", upper)
		material.set_shader_parameter("base_inverse", base.global_transform.affine_inverse())
	fog_quad = MeshInstance3D.new()
	fog_quad.name = "ExteriorFog"
	var quad := QuadMesh.new()
	quad.size = Vector2(2,2)
	fog_quad.mesh = quad
	fog_quad.material_override = fog_material
	fog_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	fog_quad.extra_cull_margin = 16384
	add_child(fog_quad)
	_cloud_material = ShaderMaterial.new()
	_cloud_material.shader = preload("res://assets/shaders/arctic_cloud_deck.gdshader")
	_cloud_material.render_priority = -100
	_cloud_material.set_shader_parameter("cloud_noise", preload("res://assets/shaders/arctic_cloud_noise.tres"))
	var wind: Vector3 = _wind_material.get_shader_parameter("wind_direction")
	_cloud_wind = Vector2(wind.x, wind.z).normalized()
	_cloud_material.set_shader_parameter("wind_direction", _cloud_wind)
	fog_material.set_shader_parameter("wind_direction", _cloud_wind)
	_storm_cloud_weight = float(enabled)
	_cloud_quad = fog_quad.duplicate() as MeshInstance3D
	_cloud_quad.name = "SkyCloudDeck"
	_cloud_quad.material_override = _cloud_material
	add_child(_cloud_quad)

func advance(camera: Camera3D, indoor_mix: float, delta: float, sheltered: bool) -> void:
	_elapsed += delta
	var wave := sin(_elapsed * TAU / maxf(gust_period, 4.0) - 0.8) * 0.5 + 0.5
	var burst := sin(_elapsed * 0.83) * 0.045 + sin(_elapsed * 0.43 + 0.4) * 0.065
	gust = smoothstep(0.23, 0.96, wave + burst)
	# Integrate the speed instead of rescaling the entire weather history.
	_drift_phase += delta * lerpf(0.62, 1.18, gust)
	fog_material.set_shader_parameter("drift_phase", _drift_phase)
	outside_weight = (1.0 - indoor_mix) if enabled else 0.0
	var point := camera.get_global_transform_interpolated().origin
	var reset := camera != _camera or point.distance_to(_last_position) > 8.0
	global_position = point + Vector3(-3.0, 1.5, -1.0)
	_camera = camera
	_last_position = point
	var wake := Vector3(0.0, -1000.0, 0.0)
	var was_exposed := flakes.visible
	var exposed := enabled
	if sheltered:
		for portal: AcousticPortal in get_tree().get_nodes_in_group("acoustic_portals"):
			if point.distance_to(portal.global_position) < 18.0:
				global_position = portal.global_position - portal.global_basis.z * 6.0 + Vector3.UP * 2.0
				wake = global_position - Vector3.UP
				break
	_ground_poll -= delta
	if exposed and (reset or _ground_poll <= 0.0):
		_ground_poll = 0.2
		var query := PhysicsRayQueryParameters3D.create(global_position + Vector3.UP, global_position - Vector3.UP * 12.0, 1)
		var ground := get_world_3d().direct_space_state.intersect_ray(query)
		_ground_height = (ground.position as Vector3).y if not ground.is_empty() else -1000.0
	_wind_material.set_shader_parameter("ground_height", _ground_height)
	_wind_material.set_shader_parameter("wake_center", wake)
	_wind_material.set_shader_parameter("gust", gust)
	if fog_color != _last_fog_color:
		_last_fog_color = fog_color
		snow_material.set_shader_parameter("haze_color", fog_color)
		fog_material.set_shader_parameter("storm_color", fog_color)
		_cloud_material.set_shader_parameter("storm_color", fog_color)
	if not is_instance_valid(_pedestrian_portal):
		_pedestrian_portal = get_tree().get_first_node_in_group("pedestrian_weather_portal") as AcousticPortal
	var open_amount := 0.0
	if exposed and is_instance_valid(_pedestrian_portal) and point.distance_squared_to(_pedestrian_portal.global_position) < 225.0:
		open_amount = _pedestrian_portal.openness()
		snow_material.set_shader_parameter("threshold_inverse", _pedestrian_portal.global_transform.affine_inverse())
	snow_material.set_shader_parameter("threshold_openness", open_amount)
	snow_material.set_shader_parameter("threshold_gust", gust)
	flakes.visible = exposed
	flakes.emitting = exposed
	if exposed and (reset or not was_exposed): flakes.restart()
	flakes.speed_scale = lerpf(0.9, 1.08, gust)
	snow_material.set_shader_parameter("opacity", lerpf(0.62, 0.81, gust))
	fog_quad.global_position = point
	fog_quad.visible = enabled
	fog_material.set_shader_parameter("visibility_distance", visibility_distance())
	fog_material.set_shader_parameter("ground_height", _ground_height)
	fog_material.set_shader_parameter("gust", gust)
	if exposed:
		_update_fog_lights(point, delta, reset or not was_exposed)
	elif was_exposed:
		fog_material.set_shader_parameter("lamp_count", 0)
	_storm_cloud_weight = move_toward(_storm_cloud_weight, float(enabled), delta / 2.4)
	_cloud_quad.global_position = point
	var shadow_strength := cloud_shadow_strength * lerpf(1.0, 0.60, _storm_cloud_weight)
	if _storm_cloud_weight != _last_cloud_weight:
		_last_cloud_weight = _storm_cloud_weight
		_cloud_material.set_shader_parameter("storm_weight", _storm_cloud_weight)
	RenderingServer.global_shader_parameter_set(&"arctic_cloud_weather", Vector4(_cloud_wind.x, _cloud_wind.y, _storm_cloud_weight, shadow_strength))

func set_weather_light(sun: DirectionalLight3D, environment: Environment) -> void:
	var direction := sun.global_basis.z.normalized()
	var sky_light := 0.0
	var solar_radiance := Vector3.ZERO
	if sun.is_visible_in_tree() and sun.light_energy > 0.0:
		var color := sun.light_color.srgb_to_linear()
		# The sky may already be black while the directional light is still enabled.
		var sky_energy := 0.0
		if environment.background_mode == Environment.BG_SKY and environment.sky != null:
			sky_energy = clampf(environment.background_energy_multiplier / REFERENCE_SKY_ENERGY, 0.0, 1.4)
		var direct := sun.light_energy * smoothstep(0.0, 0.19, direction.y) * minf(sky_energy, 1.0)
		solar_radiance = Vector3(color.r, color.g, color.b) * direct
		sky_light = smoothstep(0.0, 0.16, direction.y) * sky_energy * smoothstep(0.0, 0.28, sun.light_energy)
	if direction != _last_sun_direction:
		_last_sun_direction = direction
		_cloud_material.set_shader_parameter("sun_direction", direction)
	var weather_light := Vector4(solar_radiance.x, solar_radiance.y, solar_radiance.z, sky_light)
	if weather_light == _last_weather_light:
		return
	_last_weather_light = weather_light
	_cloud_material.set_shader_parameter("solar_radiance", solar_radiance)
	_cloud_material.set_shader_parameter("sky_light", sky_light)
	var diffuse_light := sky_light * 0.88 + solar_radiance.dot(Vector3(0.2126, 0.7152, 0.0722)) * 0.11
	fog_material.set_shader_parameter("diffuse_weather_light", diffuse_light)
	snow_material.set_shader_parameter("diffuse_weather_light", diffuse_light)

func _update_fog_lights(origin: Vector3, delta: float, reset: bool) -> void:
	var positions := PackedVector4Array()
	var colors := PackedVector4Array()
	positions.resize(MAX_FOG_LIGHTS)
	colors.resize(MAX_FOG_LIGHTS)
	var next_visibility := {}
	var count := 0
	var space := get_world_3d().direct_space_state
	for lamp: Node3D in get_tree().get_nodes_in_group("blizzard_approach_lights"):
		if not lamp.is_visible_in_tree() or count == MAX_FOG_LIGHTS: continue
		var offset := lamp.global_position - origin
		var distance := offset.length()
		if distance > FOG_LIGHT_DISTANCE or distance < 0.01: continue
		var radius := float(lamp.get_meta("blizzard_radius"))
		var direction := offset / distance
		var color: Color
		var energy: float
		if lamp is SpotLight3D:
			var facing := direction.dot(lamp.global_basis.z.normalized())
			var edge := cos(deg_to_rad(lamp.spot_angle))
			energy = lamp.light_energy * smoothstep(maxf(0.0, edge - 0.28), minf(1.0, edge + 0.08), facing) * 0.67
			if lamp.distance_fade_enabled:
				energy *= 1.0 - smoothstep(lamp.distance_fade_begin, lamp.distance_fade_begin + lamp.distance_fade_length, distance)
			energy *= float(lamp.get_meta("blizzard_gain", 1.0))
			color = lamp.light_color.srgb_to_linear()
		elif lamp is MeshInstance3D:
			var lens := lamp.mesh.material as StandardMaterial3D
			energy = lens.emission_energy_multiplier * 0.76 if lens.emission_enabled else 0.0
			color = lens.emission.srgb_to_linear()
		if energy <= 0.0: continue
		# A tripod's simplified collision cylinder encloses both optical centres.
		var endpoint := lamp.global_position - direction * minf(radius * 0.46, distance * 0.5)
		var query := PhysicsRayQueryParameters3D.create(origin, endpoint, 1)
		var mount := lamp.get_parent() as StaticBody3D
		if mount:
			query.exclude = [mount.get_rid()]
			query.to = lamp.global_position
		var clear := float(space.intersect_ray(query).is_empty())
		var id := lamp.get_instance_id()
		var previous := float(_lamp_visibility.get(id, clear))
		var weight := clear if reset else move_toward(previous, clear, delta * 9.0)
		next_visibility[id] = weight
		if weight <= 0.0: continue
		energy = weight * energy / (1.0 + energy * 0.75)
		energy *= 1.0 - smoothstep(FOG_LIGHT_DISTANCE * 0.75, FOG_LIGHT_DISTANCE, distance)
		var position := lamp.global_position
		positions[count] = Vector4(position.x, position.y, position.z, radius)
		colors[count] = Vector4(color.r, color.g, color.b, energy)
		count += 1
	_lamp_visibility = next_visibility
	fog_material.set_shader_parameter("lamp_position_radius", positions)
	fog_material.set_shader_parameter("lamp_color_energy", colors)
	fog_material.set_shader_parameter("lamp_count", count)

func _exit_tree() -> void:
	RenderingServer.global_shader_parameter_set(&"arctic_cloud_weather", Vector4.ZERO)

func set_fog_quality(quality: int) -> void:
	flakes.amount_ratio = lerpf(0.56, 1.0, clampf(quality / 2.0, 0.0, 1.0))
	_cloud_material.set_shader_parameter("cloud_steps", 8 + 4 * clampi(quality, 0, 2))

func visibility_distance() -> float:
	return lerpf(calm_visibility, gust_visibility, gust)

func sunlight_transmission() -> float:
	return lerpf(1.0, lerpf(0.72, 0.34, gust), _storm_cloud_weight)

func local_storm_intensity() -> float:
	return storm_intensity_at_opening() * outside_weight

func storm_intensity_at_opening() -> float:
	return lerpf(0.55, 1.0, gust) * 0.87 if enabled else 0.0
