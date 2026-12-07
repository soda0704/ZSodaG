extends RefCounted
## Shared accumulation profile for terrain authoring and movement through deep snow.

const DEPTH_FILE := "res://assets/environments/snow/interactive_snow_depth.res"
const DEPTH_ORIGIN := Vector2i(-512, -768)
const PROFILE_RANGE := 3.0
const DEPTH_RANGE := 1.0
const SnowRouteLayout := preload("res://scripts/effects/snow_route_layout.gd")
const ENTRY_DEPTH_FILE := "res://assets/environments/snow/route/entry_depth.res"
const ENTRY_BOUNDS := Rect2(-48.0, -16.0, 10.0, 32.0)
const ENTRY_SCALE := 0.32
static var _entry_image: Image
static var _depth_image: Image
var _wind := FastNoiseLite.new()
var _broad := FastNoiseLite.new()
var _small := FastNoiseLite.new()

func _init() -> void:
	_wind.seed = 41981
	_wind.frequency = 0.044
	_broad.seed = 81731
	_broad.frequency = 0.016
	_small.seed = 65323
	_small.frequency = 0.135

func thickness(point: Vector2) -> float:
	var wind_space := point.rotated(-atan2(0.4, 1.0))
	var swell := _broad.get_noise_2d(point.x, point.y)
	var warped_crosswind := wind_space.y + 11.0 * swell
	var crest := _wind.get_noise_2d(wind_space.x * 0.23, warped_crosswind)
	var cluster := smoothstep(-0.43, 0.48, _broad.get_noise_2d(point.x + 350.0, point.y - 161.0))
	var windward := smoothstep(-0.34, 0.60, crest)
	var large_drift := windward * (0.72 + 2.24 * cluster)
	var small_crest := _small.get_noise_2d(wind_space.x * 0.46 + 13.0, warped_crosswind)
	var pocket := smoothstep(-0.25, 0.66, small_crest)
	# Small deposits fill the gaps between broader crests and fade underneath their peaks.
	var small_drift := pocket * (0.26 + 0.48 * (1.0 - windward))
	return minf(1.0, (large_drift + small_drift * (1.0 - windward * 0.65)) / PROFILE_RANGE)

static func route_x_at(z: float) -> float:
	return SnowRouteLayout.center_x(z)

static func entry_depth(point: Vector2) -> float:
	if not ENTRY_BOUNDS.has_point(point):
		return 0.0
	if _entry_image == null:
		var texture := load(ENTRY_DEPTH_FILE) as Texture2D
		if texture == null:
			return 0.0
		_entry_image = texture.get_image()
	var pixel := (point - ENTRY_BOUNDS.position) / ENTRY_BOUNDS.size * Vector2(_entry_image.get_size()) - Vector2.ONE * 0.5
	return _sample_depth(_entry_image, pixel) * ENTRY_SCALE

static func _sample_depth(image: Image, pixel: Vector2) -> float:
	var grid := Vector2i(pixel.floor())
	var last := image.get_size() - Vector2i.ONE
	var lo := grid.clamp(Vector2i.ZERO, last)
	var hi := (grid + Vector2i.ONE).clamp(Vector2i.ZERO, last)
	var fraction := pixel - Vector2(grid)
	var upper := lerpf(image.get_pixelv(lo).r, image.get_pixel(hi.x, lo.y).r, fraction.x)
	var lower := lerpf(image.get_pixel(lo.x, hi.y).r, image.get_pixelv(hi).r, fraction.x)
	return lerpf(upper, lower, fraction.y)

func depth_for_walking(point: Vector2) -> float:
	if _depth_image == null:
		var texture := load(DEPTH_FILE) as Texture2D
		if texture == null:
			return 0.0
		_depth_image = texture.get_image()
	var local := point - Vector2(DEPTH_ORIGIN)
	if not Rect2(Vector2.ZERO, Vector2(_depth_image.get_size())).has_point(local):
		return 0.0
	return maxf(_sample_depth(_depth_image, local) * DEPTH_RANGE, entry_depth(point))
