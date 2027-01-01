extends Node3D
## Layer wind-packed snow on exposed metal without changing shared glTF materials.
const RIME := preload("res://assets/shaders/mast_rime.gdshader")
const POWDER := preload("res://assets/environments/snow/snow006/runtime_albedo_ao.res")
const CRUST := preload("res://assets/environments/snow/snow006/runtime_normal_rough.res")

@export var cover_supplies := false


func _ready() -> void:
	if cover_supplies:
		cover_exterior(self, {})
		return
	for path in ["Antenna_CentralLattice", "Antenna_Footings", "Antenna_ScienceMast", "structure/structure_mesh"]:
		var part := get_node_or_null(path) as MeshInstance3D
		if not part:
			continue
		for index in part.mesh.get_surface_count():
			var source := part.mesh.surface_get_material(index) as StandardMaterial3D
			if not source or not source.albedo_texture or source.emission_enabled:
				continue
			if part.name == &"structure_mesh" and source.resource_name not in ["Tower1_Material", "Platform_Material"]:
				continue
			part.set_surface_override_material(index, _coat(source))


static func _coat(source: StandardMaterial3D) -> ShaderMaterial:
	var coat := ShaderMaterial.new()
	coat.shader = RIME
	coat.set_shader_parameter("paint", source.albedo_texture)
	coat.set_shader_parameter("relief", source.normal_texture)
	coat.set_shader_parameter("orm", source.roughness_texture)
	coat.set_shader_parameter("finish", Vector3(source.metallic, source.roughness, source.normal_scale if source.normal_enabled else 0.0))
	coat.set_shader_parameter("powder", POWDER)
	coat.set_shader_parameter("crust", CRUST)
	coat.resource_name = source.resource_name
	return coat


static func cover_exterior(branch: Node, cache: Dictionary) -> void:
	var compatibility := RenderingServer.get_current_rendering_method() == "gl_compatibility"
	for part: MeshInstance3D in branch.find_children("*", "MeshInstance3D", true, false):
		if not part.mesh:
			continue
		# Small markers share their meshes and are only useful within the approach.
		if part.name in [&"approach_beacon", &"entry_post", &"cargo_pallet"]:
			part.visibility_range_end = 145.0
			part.visibility_range_end_margin = 12.0
		elif part.name in [&"Left", &"Right", &"Tripod"]:
			part.visibility_range_end = 110.0
			part.visibility_range_end_margin = 10.0
		var bounds := part.global_transform * part.get_aabb()
		var snow_line := bounds.position.y if bounds.size.y > 0.65 else -1000.0
		if not compatibility:
			part.set_instance_shader_parameter("snow_line", snow_line)
		for i in part.mesh.get_surface_count():
			var source := part.get_active_material(i) as StandardMaterial3D
			if not source or source.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
				continue
			if source.emission_enabled and not source.emission_texture:
				continue
			var key: Variant = source
			if compatibility: key = [source, snow_line]
			if not cache.has(key):
				var coat := _coat(source)
				if compatibility: coat.set_shader_parameter("snow_line", snow_line)
				coat.set_shader_parameter("tint", source.albedo_color)
				coat.set_shader_parameter("drift", 1.0)
				if source.emission_texture:
					coat.set_shader_parameter("lamp_mask", source.emission_texture)
					coat.set_shader_parameter("lamp_strength", source.emission_energy_multiplier)
				cache[key] = coat
			if part.material_override:
				part.material_override = cache[key]
				break
			part.set_surface_override_material(i, cache[key])
