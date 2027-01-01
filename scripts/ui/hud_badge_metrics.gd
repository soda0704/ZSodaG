extends RefCounted
## Cache belongs to one HUD and one font, including the fallback glyphs.
const MAX_ENTRIES := 128
var _font: Font
var _cache := {}


func _init(font: Font) -> void:
	_font = font


func measure(value: String, font_size: int) -> Dictionary:
	var cache_key := "%d/%s" % [font_size, value]
	if _cache.has(cache_key): return _cache[cache_key]
	var line := TextLine.new()
	line.add_string(value, _font, font_size)
	var server := TextServerManager.get_primary_interface()
	var bounds := Rect2()
	var has_ink := false
	var advance := 0.0
	# Center the visible glyphs, including font bearings and controller fallback fonts.
	for glyph in server.shaped_text_get_glyphs(line.get_rid()):
		for repeat_index in int(glyph.repeat):
			if glyph.font_rid.is_valid():
				var glyph_size := server.font_get_glyph_size(glyph.font_rid, Vector2i(glyph.font_size, 0), glyph.index)
				var glyph_offset := server.font_get_glyph_offset(glyph.font_rid, Vector2i(glyph.font_size, 0), glyph.index)
				if glyph_size.x > 0.0 and glyph_size.y > 0.0:
					var ink := Rect2(Vector2(advance, 0) + glyph.offset + glyph_offset, glyph_size)
					bounds = bounds.merge(ink) if has_ink else ink
					has_ink = true
			advance += float(glyph.advance)
	if not has_ink:
		bounds = Rect2(Vector2(0, -line.get_line_ascent()), line.get_size())
	var extent := Vector2(maxf(24, maxf(line.get_size().x, bounds.size.x) + 12), maxf(font_size + 10, bounds.size.y + 10))
	var result := {"extent": extent, "baseline": extent * 0.5 - bounds.get_center()}
	if _cache.size() >= MAX_ENTRIES:
		_cache.erase(_cache.keys()[0])
	_cache[cache_key] = result
	return result
