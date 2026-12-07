extends SceneTree

const MODEL := "res://assets/models/architecture/arctic_base_rebuild/arctic_base_rebuild.glb"
const COLLISION := "res://assets/models/architecture/arctic_base_rebuild/shell_collision.res"
const ROOF_BASE_HEIGHT := 6.1


func _initialize() -> void:
	var scene := load(MODEL) as PackedScene
	if scene == null:
		push_error("Cannot load the arctic exterior model: " + MODEL)
		quit(1)
		return

	var model := scene.instantiate()
	var envelope := model.get_node_or_null("Polar_Envelope") as MeshInstance3D
	if envelope == null or envelope.mesh == null:
		push_error("The arctic exterior model must contain a Polar_Envelope mesh.")
		model.free()
		quit(1)
		return

	var triangles := envelope.mesh.get_faces()
	var faces := PackedVector3Array()
	for i in range(0, triangles.size(), 3):
		var a := envelope.transform * triangles[i]
		var b := envelope.transform * triangles[i + 1]
		var c := envelope.transform * triangles[i + 2]
		var outward := (c - a).cross(b - a)
		if outward.length_squared() < 1e-14:
			continue
		# The upper sheet already collides from both sides. Omit its parallel underside.
		if minf(a.y, minf(b.y, c.y)) > ROOF_BASE_HEIGHT and outward.normalized().y < -0.5:
			continue
		faces.append(a)
		faces.append(b)
		faces.append(c)
	model.free()

	if faces.is_empty():
		push_error("The arctic exterior mesh produced no collision triangles.")
		quit(1)
		return

	var shape := ConcavePolygonShape3D.new()
	shape.set_faces(faces)
	shape.backface_collision = true
	var result := ResourceSaver.save(shape, COLLISION, ResourceSaver.FLAG_COMPRESS)
	if result == OK:
		print("Exterior collision triangles: ", faces.size() / 3)
	else:
		push_error("Cannot save exterior collision: " + error_string(result))
	quit(0 if result == OK else 1)
