extends SceneTree
## Bakes the shallow snow around the two west entrances at 6.25 cm per texel.
const Profile := preload("res://scripts/effects/snow_drift_profile.gd")

func _initialize() -> void:
	var bounds := Profile.ENTRY_BOUNDS
	var size := Vector2i(bounds.size * 16.0)
	var image := Image.create_empty(size.x, size.y, false, Image.FORMAT_R8)
	for y in size.y:
		for x in size.x:
			var p := bounds.position + (Vector2(x, y) + Vector2.ONE * 0.5) / 16.0
			image.set_pixel(x, y, Color(_depth(p) / Profile.ENTRY_SCALE, 0, 0))
	var status := ResourceSaver.save(ImageTexture.create_from_image(image), Profile.ENTRY_DEPTH_FILE, ResourceSaver.FLAG_COMPRESS)
	quit(0 if status == OK else 1)

func _depth(p: Vector2) -> float:
	var collars := [Vector4(-39.55, -5.67, 1.38, 0.30), Vector4(-39.43, 0.48, 0.73, 0.13),
		Vector4(-39.25, 1.73, 1.07, 0.18), Vector4(-38.95, 4.25, 1.59, 0.27)]
	var depth := 0.0
	for collar: Vector4 in collars:
		var lateral := p.y - collar.y
		var offset := Vector2((p.x - collar.x - 0.27 * lateral) / collar.z, lateral / 0.62)
		depth = maxf(depth, collar.w * exp(-offset.length_squared()))
	var vestibule := 1.0 - smoothstep(0.46, 1.12, absf(p.y - 3.0))
	var garage := 1.0 - smoothstep(2.4, 3.3, absf(p.y + 2.5))
	var apron := maxf(vestibule, garage) * (0.036 + 0.016 * sin(p.x * 2.0 + p.y * 1.4))
	var ends := smoothstep(-47.5, -42.1, p.x) * (1.0 - smoothstep(-38.65, -38.08, p.x))
	return maxf(depth, apron) * ends
