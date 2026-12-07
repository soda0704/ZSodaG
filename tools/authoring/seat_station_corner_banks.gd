extends SceneTree
## Seats the permanent wind-packed corner banks in Terrain3D's heightfield.
## The loose top layer is baked separately by shape_snow_drifts.gd.
const BASE_LEVEL := -0.29
const TERRAIN := "res://assets/environments/snow/expanded_terrain/"

func _initialize() -> void:
	for cell: Vector2i in [Vector2i(-1, -1), Vector2i(-1, 0), Vector2i(0, -1), Vector2i.ZERO]:
		var path := TERRAIN + Terrain3DUtil.location_to_filename(cell)
		var region := load(path) as Terrain3DRegion
		region.location = cell
		var grid := region.get_height_map().duplicate() as Image
		var origin := cell * region.get_region_size()
		var sx := -1.0 if cell.x < 0 else 1.0
		var sz := -1.0 if cell.y < 0 else 1.0
		var edits := 0
		for z in range(10, 30):
			for x in range(10, 30):
				var at := Vector2(sx * x, sz * z)
				var surface := _surface(at, sx, sz)
				if surface <= BASE_LEVEL:
					continue
				var pixel := Vector2i(at) - origin
				var current := grid.get_pixelv(pixel).r
				var height := maxf(surface, current)
				if is_finite(current) and height > current + 0.0001:
					grid.set_pixelv(pixel, Color(height, 0, 0))
					edits += 1
		region.set_height_map(grid)
		region.set_modified(true)
		if region.save(path, false) != OK:
			quit(1)
			return
		print("Corner ", cell, " has ", edits, " shaped terrain samples")
	quit()

func _surface(at: Vector2, sx: float, sz: float) -> float:
	var p := at.abs()
	var along := (p.x - p.y) * 0.707107
	var distance := (p.x + p.y - 25.65) * 0.707107
	var lee := 0.5 + 0.24 * sx + 0.18 * sz
	var toe := 10.05 + 2.35 * lee + 0.44 * sin(along * 0.42 + sx)
	var sweep := 0.55 * sz - 0.70 * sx + 0.29 * maxf(distance, 0.0)
	var slope := 1.0 - smoothstep(0.9, toe, distance)
	var shoulder := 1.0 - smoothstep(0.9, 8.0 + 1.6 * lee, absf(along - sweep))
	var footprint := smoothstep(10.0, 12.5, minf(p.x, p.y)) * smoothstep(-0.54, 1.46, distance)
	var peak := 3.02 + 0.36 * lee
	var crest := peak * slope * shoulder * footprint
	var skirt := smoothstep(0.02, 0.85, crest)
	return BASE_LEVEL + crest + 0.045 * sin(at.x * 0.71 + at.y * 0.38) * skirt
