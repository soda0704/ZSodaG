extends Node3D
## A low battery setting keeps the route visible during a station blackout.
const Snow := preload("res://scripts/effects/mast_rime.gd")
const STANDBY := 0.26

var _beams: Array[SpotLight3D] = []
var _lenses: Array[StandardMaterial3D] = []
var _reflectors: Array[ShaderMaterial] = []


func _ready() -> void:
	var terrain := get_node_or_null("../Terrain3D") as Terrain3D
	Snow.cover_exterior(self, {})
	_tune_markers()
	var glass: StandardMaterial3D
	for child in get_children():
		if not child.has_meta("target"):
			continue
		var point: Vector2 = child.get_meta("target")
		var target := Vector3(point.x, 0, point.y)
		if terrain and terrain.data:
			var height := terrain.data.get_surface_height(target)
			if is_finite(height):
				target.y = height
		for side in ["Left", "Right"]:
			var head := child.get_node("Fixture/" + side) as MeshInstance3D
			var beam := child.get_node(side) as SpotLight3D
			# The imported glass faces +Z. Aim both housings from their own hinges.
			var spread := -1.25 if side == "Left" else 1.25
			var aim: Vector3 = target + child.global_basis.x * spread
			head.look_at(aim, Vector3.UP, true)
			beam.global_position = head.global_position + head.global_basis.z.normalized() * 0.14
			beam.look_at(aim)
			_beams.append(beam)
			for i in head.mesh.get_surface_count():
				var material := head.get_active_material(i)
				if material is ShaderMaterial:
					if not _reflectors.has(material):
						_reflectors.append(material)
				elif material is StandardMaterial3D and material.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
					if not glass:
						glass = material.duplicate()
						# Keep the emitting face in the depth pass, ahead of the storm overlay.
						glass.transparency = BaseMaterial3D.TRANSPARENCY_DISABLED
						glass.cull_mode = BaseMaterial3D.CULL_BACK
						glass.emission_enabled = true
						glass.emission = beam.light_color
						_lenses.append(glass)
					head.set_surface_override_material(i, glass)
	var circuit := get_node_or_null("../../BasePowerLightingController") as BasePowerLightingController
	if circuit:
		circuit.lighting_state_changed.connect(_set_power)
	_set_power(circuit != null and circuit.is_standard_powered)


# Separate the amber landing lights from the lower-intensity entrance markers.
func _tune_markers() -> void:
	var markers := {}
	for mesh: MeshInstance3D in find_children("*", "MeshInstance3D", true, false):
		if not mesh.mesh:
			continue
		for i in mesh.mesh.get_surface_count():
			var source := mesh.get_active_material(i) as StandardMaterial3D
			if not source or not source.resource_name.begins_with("amber_fresnel"):
				continue
			if not markers.has(source):
				var lens := source.duplicate() as StandardMaterial3D
				var landing := mesh.name == &"approach_beacon"
				lens.emission = Color("ffac4e") if landing else Color("ffc779")
				lens.emission_energy_multiplier = 2.0 if landing else 1.35
				markers[source] = lens
			mesh.set_surface_override_material(i, markers[source])


func _set_power(powered: bool) -> void:
	var intensity := 1.0 if powered else STANDBY
	for beam in _beams:
		beam.light_energy = 16.0 * intensity
	for lens in _lenses:
		lens.emission_energy_multiplier = 2.65 * intensity
	for reflector in _reflectors:
		reflector.set_shader_parameter("lamp_strength", 8.0 * intensity)
