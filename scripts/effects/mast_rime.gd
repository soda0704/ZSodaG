extends Node3D
## Layer wind-packed snow on exposed metal without changing shared glTF materials.
const RIME := preload("res://assets/shaders/mast_rime.gdshader")
const POWDER := preload("res://assets/environments/snow/snow006/runtime_albedo_ao.res")
const CRUST := preload("res://assets/environments/snow/snow006/runtime_normal_rough.res")

func _ready() -> void:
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
			var coat := ShaderMaterial.new()
			coat.shader = RIME
			coat.set_shader_parameter("paint", source.albedo_texture)
			coat.set_shader_parameter("relief", source.normal_texture)
			coat.set_shader_parameter("orm", source.roughness_texture)
			coat.set_shader_parameter("finish", Vector3(source.metallic, source.roughness, source.normal_scale if source.normal_enabled else 0.0))
			coat.set_shader_parameter("powder", POWDER)
			coat.set_shader_parameter("crust", CRUST)
			part.set_surface_override_material(index, coat)
