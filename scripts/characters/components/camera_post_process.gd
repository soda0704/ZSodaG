extends Control
## Screen effect belongs to the local player's active camera, below the HUD.
@export var effect_enabled := true:
	set(value):
		effect_enabled = value
		if is_node_ready(): _update_visibility()

@onready var player: GamePlayer = get_parent().get_parent()
@onready var camera: Camera3D = player.get_node("Head/Camera3D")
@onready var effect_material: ShaderMaterial = $Effect.material
var motion_blur_enabled := false
var motion_blur_strength := 0.35
var _previous_pose := Transform3D.IDENTITY
var _history_valid := false
var _cooldown := 0.12
var _direction := Vector2.ZERO
var _radial := 0.0
var _lens_amount := 1.0
var _vestibule_portal: AcousticPortal
var _vestibule_adaptation := 0.0

func _ready() -> void:
	get_viewport().size_changed.connect(_sync_resolution)
	_sync_resolution()
	_update_visibility()
	var quality := get_node("/root/GameMenu/GraphicsQuality")
	quality.camera_effects_changed.connect(_apply_motion_settings)
	_apply_motion_settings(bool(quality.values.get("MotionBlur", false)), float(quality.values.get("MotionBlurStrength", 35)) / 100.0)

func _sync_resolution() -> void:
	var size:=Vector2(get_viewport().get_texture().get_size()).max(Vector2.ONE)
	$Effect.material.set_shader_parameter("resolution",size)

func project_overlay_point(point: Vector2) -> Vector2:
	if not visible or _lens_amount <= 0.0:
		return point
	var size := get_viewport().get_visible_rect().size.max(Vector2.ONE)
	var sensor := Vector2(size.x / size.y, 1.0)
	var source := point / size * 2.0 - Vector2.ONE
	var lens := float(effect_material.get_shader_parameter("barrel_strength")) * _lens_amount
	var output := source
	# Invert the shader's radial lookup for world-space HUD markers.
	for step in 8:
		var radius_squared := (output * sensor).length_squared() / sensor.length_squared()
		output = source * ((1.0 + lens) / (1.0 + lens * radius_squared))
	return (output + Vector2.ONE) * 0.5 * size

func _apply_motion_settings(enabled: bool, strength: float) -> void:
	motion_blur_enabled = enabled
	motion_blur_strength = clampf(strength, 0.0, 1.0)
	reset_motion_history()

func reset_motion_history(reset_parallax: bool = true) -> void:
	if reset_parallax and is_node_ready():
		set_housing_motion(Vector2.ZERO, 0.0, 1.0)
	_history_valid = false
	_cooldown = 0.12
	_direction = Vector2.ZERO
	_radial = 0.0
	if is_node_ready():
		effect_material.set_shader_parameter("motion_blur_enabled", false)
		effect_material.set_shader_parameter("blur_direction", Vector2.ZERO)
		effect_material.set_shader_parameter("radial_blur", 0.0)

func set_housing_motion(offset: Vector2, rotation: float, sensor_scale: float) -> void:
	var height := maxf(get_viewport().get_visible_rect().size.y, 1.0)
	effect_material.set_shader_parameter("vignette_offset", offset / height)
	effect_material.set_shader_parameter("vignette_rotation", rotation)
	effect_material.set_shader_parameter("vignette_scale", sensor_scale)


func _process(delta: float) -> void:
	_update_visibility()
	# The journal's projected page hit tests use the undistorted camera projection.
	var reading := player._is_journal_open()
	var look_active: bool = visible and not reading and not player.is_bunk_busy() and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED and not get_node("/root/GameMenu").is_menu_open()
	var lens_amount := move_toward(_lens_amount, 0.0 if reading else 1.0, delta * 8.0)
	if lens_amount != _lens_amount:
		_lens_amount = lens_amount
		effect_material.set_shader_parameter("lens_amount", _lens_amount)
	_update_vestibule_adaptation(delta, visible and not reading)
	if not look_active or not motion_blur_enabled or motion_blur_strength <= 0.0 or delta <= 0.0 or delta > 0.15:
		if _history_valid: reset_motion_history(false)
		return
	var pose := camera.get_global_transform_interpolated()
	if not _history_valid:
		_previous_pose = pose
		_history_valid = true
	var displacement := pose.origin - _previous_pose.origin
	var angle := pose.basis.get_rotation_quaternion().angle_to(_previous_pose.basis.get_rotation_quaternion())
	if displacement.length() > 2.0 or angle > deg_to_rad(45.0):
		reset_motion_history()
		return
	_cooldown = maxf(0.0, _cooldown - delta)
	if _cooldown > 0.0:
		_previous_pose = pose
		return
	# Approximate shutter flow at 8 m, using the render-interpolated camera pose.
	# No previous-frame image is accumulated, so blur cannot leave ghost trails.
	var flow := projected_shutter_flow(camera, pose, _previous_pose)
	var shutter_ratio := (1.0 / 60.0) / delta * motion_blur_strength
	var target_direction := (flow * shutter_ratio).limit_length(0.012)
	var target_radial := clampf(-pose.basis.z.dot(displacement) / 8.0 * shutter_ratio, -0.012, 0.012)
	var smoothing := 1.0 - exp(-18.0 * delta)
	_direction = _direction.lerp(target_direction, smoothing)
	_radial = lerpf(_radial, target_radial, smoothing)
	_previous_pose = pose
	effect_material.set_shader_parameter("blur_direction", _direction)
	effect_material.set_shader_parameter("radial_blur", _radial)
	effect_material.set_shader_parameter("motion_blur_enabled", _direction.length() + absf(_radial) > 0.00002)

func _update_vestibule_adaptation(delta: float, active: bool) -> void:
	var target := 0.0
	if active:
		if not is_instance_valid(_vestibule_portal):
			_vestibule_portal = get_tree().get_first_node_in_group("pedestrian_weather_portal") as AcousticPortal
		if is_instance_valid(_vestibule_portal):
			var local := _vestibule_portal.to_local(camera.get_global_transform_interpolated().origin)
			if local.y > 0.35 and local.y < 3.0:
				var depth := smoothstep(0.06, 0.92, local.z) * (1.0 - smoothstep(2.4, 4.0, local.z))
				var width := 1.0 - smoothstep(1.75, 2.8, absf(local.x))
				var toward_snow := maxf(camera.global_basis.z.dot(_vestibule_portal.global_basis.z.normalized()), 0.0)
				target = depth * width * (1.0 - 0.75 * toward_snow * _vestibule_portal.openness())
	var speed := 1.65 if target > _vestibule_adaptation else 4.2
	var adaptation := lerpf(_vestibule_adaptation, target, 1.0 - exp(-speed * delta))
	if adaptation != _vestibule_adaptation:
		_vestibule_adaptation = adaptation
		effect_material.set_shader_parameter("vestibule_adaptation", _vestibule_adaptation)

func _update_visibility() -> void:
	visible = effect_enabled and player.is_local_player() and camera.is_current()


static func projected_shutter_flow(active_camera: Camera3D, pose: Transform3D, previous: Transform3D) -> Vector2:
	var previous_point := previous.origin - previous.basis.z * 8.0
	var local_point := pose.affine_inverse() * previous_point
	var clip := active_camera.get_camera_projection() * Vector4(local_point.x, local_point.y, local_point.z, 1.0)
	return Vector2(clip.x, -clip.y) / clip.w * 0.5 if clip.w > 0.001 else Vector2.ZERO
