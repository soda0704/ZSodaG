extends SceneTree
## Run from the project after editing snow_route_layout.gd.

const Layout := preload("res://scripts/effects/snow_route_layout.gd")
const PIXELS_PER_METRE := 8


func _initialize() -> void:
	var size := Vector2i(Layout.BOUNDS.size * PIXELS_PER_METRE)
	# Full precision keeps sub-pixel tread gradients stable along the whole route.
	var mask := Image.create_empty(size.x, size.y, false, Image.FORMAT_RGBAF)
	for y in size.y:
		for x in size.x:
			var point := Layout.BOUNDS.position + (Vector2(x, y) + Vector2(0.5, 0.5)) / PIXELS_PER_METRE
			var value := Layout.sample(point)
			mask.set_pixel(x, y, Color(value.x, value.y, value.z, value.w))
	var result := ResourceSaver.save(ImageTexture.create_from_image(mask), Layout.MASK_PATH, ResourceSaver.FLAG_COMPRESS)
	if result == OK:
		print("Snow route mask baked at ", size, " over ", Layout.BOUNDS)
	else:
		push_error("Could not save snow route mask: " + error_string(result))
	quit(0 if result == OK else 1)
