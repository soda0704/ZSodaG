extends Control
## Render the HUD to a transparent surface and bloom only its own pixels.
const BLOOM := preload("res://assets/shaders/hud_bloom.gdshader")
const INK := preload("res://assets/shaders/hud_ink_composite.gdshader")
const COVERAGE := preload("res://assets/shaders/hud_ink_coverage.gdshader")
const COVERAGE_TILE_SIZE := 16
const COMPOSITE_TILE_SIZE := 96

var ink := Control.new()
var _source := SubViewport.new()
var _coverage := SubViewport.new()
var _horizontal := SubViewport.new()
var _vertical := SubViewport.new()
var _coverage_quad: TextureRect
var _horizontal_quad: TextureRect
var _vertical_quad: TextureRect
var _core := MeshInstance2D.new()
var _has_glow := true
var _motion_trail := Vector2.ZERO


func _ready() -> void:
	for viewport in [_source, _coverage, _horizontal, _vertical]:
		viewport.disable_3d = true
		viewport.transparent_bg = true
		viewport.gui_disable_input = true
	add_child(_vertical)
	_vertical.add_child(_horizontal)
	_horizontal.add_child(_coverage)
	_coverage.add_child(_source)
	_source.add_child(ink)
	_coverage_quad = _quad(_coverage, _source.get_texture())
	var coverage_material := ShaderMaterial.new()
	coverage_material.shader = COVERAGE
	coverage_material.set_shader_parameter("source", _source.get_texture())
	coverage_material.set_shader_parameter("tile_size", COVERAGE_TILE_SIZE)
	_coverage_quad.material = coverage_material
	_horizontal_quad = _blur_quad(_horizontal, _source.get_texture(), true)
	_vertical_quad = _blur_quad(_vertical, _horizontal.get_texture(), false)
	_core.texture = _source.get_texture()
	_core.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	add_child(_core)
	var composite := ShaderMaterial.new()
	composite.shader = INK
	composite.set_shader_parameter("halo", _vertical.get_texture())
	composite.set_shader_parameter("ink_coverage", _coverage.get_texture())
	composite.set_shader_parameter("coverage_tile_size", COVERAGE_TILE_SIZE)
	_core.material = composite
	visibility_changed.connect(_update_rendering)
	_update_rendering()


func set_motion_trail(travel: Vector2) -> void:
	if travel == _motion_trail:
		return
	var was_active := _motion_trail.length_squared() > 0.003 * 0.003
	_motion_trail = travel
	_core.material.set_shader_parameter("motion_trail", travel)
	if was_active != (_motion_trail.length_squared() > 0.003 * 0.003):
		_update_rendering()


func set_glow_enabled(enabled: bool) -> void:
	if enabled == _has_glow:
		return
	_has_glow = enabled
	_core.material.set_shader_parameter("glow_enabled", enabled)
	_update_rendering()


func _update_rendering() -> void:
	var mode := SubViewport.UPDATE_ALWAYS if is_visible_in_tree() else SubViewport.UPDATE_DISABLED
	_source.render_target_update_mode = mode
	_coverage.render_target_update_mode = mode if _motion_trail.length_squared() > 0.003 * 0.003 else SubViewport.UPDATE_DISABLED
	var halo_mode := mode if _has_glow else SubViewport.UPDATE_DISABLED
	_horizontal.render_target_update_mode = halo_mode
	_vertical.render_target_update_mode = halo_mode


func fit(extent: Vector2, pixel_extent: Vector2) -> void:
	_source.size = Vector2i(pixel_extent.ceil()).max(Vector2i(2, 2))
	_source.size_2d_override = Vector2i(extent.round()).max(Vector2i.ONE)
	_source.size_2d_override_stretch = true
	_coverage.size = Vector2i((Vector2(_source.size) / COVERAGE_TILE_SIZE).ceil())
	_coverage_quad.size = _coverage.size
	var blur_size := Vector2i((_source.size * 0.5).ceil()).max(Vector2i.ONE)
	_horizontal.size = blur_size
	_vertical.size = blur_size
	_horizontal_quad.size = blur_size
	_vertical_quad.size = blur_size
	_horizontal_quad.material.set_shader_parameter("blur_step", Vector2(1.5 / extent.x, 0.0))
	_vertical_quad.material.set_shader_parameter("blur_step", Vector2(0.0, 1.5 / extent.y))
	_core.material.set_shader_parameter("halo_radius", Vector2(16.5, 16.5) / extent)
	_fit_composite(extent)


func _fit_composite(extent: Vector2) -> void:
	var grid := Vector2i((Vector2(_source.size) / COMPOSITE_TILE_SIZE).ceil())
	var vertices := PackedVector2Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()
	var corners := [Vector2.ZERO, Vector2.RIGHT, Vector2.ONE, Vector2.DOWN]
	for y in grid.y:
		for x in grid.x:
			var start := vertices.size()
			for corner in corners:
				var uv := (Vector2(x, y) + Vector2(corner)) / Vector2(grid)
				vertices.append(uv * extent)
				uvs.append(uv)
			indices.append_array(PackedInt32Array([start, start + 1, start + 2, start, start + 2, start + 3]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, Mesh.ARRAY_FLAG_USE_2D_VERTICES)
	_core.mesh = mesh
	_core.material.set_shader_parameter("composite_grid", grid)


func _blur_quad(viewport: SubViewport, texture: Texture2D, extract: bool) -> TextureRect:
	var quad := _quad(viewport, texture)
	var pass_material := ShaderMaterial.new()
	pass_material.shader = BLOOM
	pass_material.set_shader_parameter("source", texture)
	pass_material.set_shader_parameter("extract_highlights", extract)
	quad.material = pass_material
	return quad


func _quad(parent: Node, texture: Texture2D) -> TextureRect:
	var quad := TextureRect.new()
	quad.texture = texture
	quad.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	quad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	quad.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	parent.add_child(quad)
	return quad
