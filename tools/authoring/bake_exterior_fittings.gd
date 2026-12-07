extends SceneTree
## Stores the collision-only triangles baked by bake_exterior_fittings.py.
const SOURCE := "res://tools/.local/exterior_fitting_faces.bin"
const ROOF_SERVICE := preload("res://assets/models/architecture/arctic_base_rebuild/station_service_steel.res")
const OUTPUT := "res://assets/models/architecture/arctic_base_rebuild/fittings_collision.res"

func _initialize() -> void:
	var bytes := FileAccess.get_file_as_bytes(SOURCE)
	if bytes.is_empty() or bytes.size() % 36 != 0:
		push_error("Expected exterior fitting triangles from Blender.")
		quit(1)
		return
	var vertices := bytes.to_vector3_array()
	var faces := PackedVector3Array()
	for i in range(0, vertices.size(), 3):
		var a := vertices[i]
		var b := vertices[i + 1]
		var c := vertices[i + 2]
		if (b - a).cross(c - a).length_squared() > 1e-12:
			faces.append(a)
			faces.append(b)
			faces.append(c)
	# The yard rail already has its own shapes. Include the roof rails and masts only.
	var rails := ROOF_SERVICE.get_faces()
	for i in range(0, rails.size(), 3):
		if minf(rails[i].y, minf(rails[i + 1].y, rails[i + 2].y)) > 6.0:
			faces.append(rails[i])
			faces.append(rails[i + 1])
			faces.append(rails[i + 2])
	var shape := ConcavePolygonShape3D.new()
	shape.backface_collision = true
	shape.set_faces(faces)
	var result := ResourceSaver.save(shape, OUTPUT, ResourceSaver.FLAG_COMPRESS)
	print("Exterior fittings collision: ", faces.size() / 3, " triangles")
	quit(0 if result == OK else 1)
