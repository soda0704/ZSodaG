shader_type canvas_item;
render_mode unshaded, blend_premul_alpha;

uniform sampler2D halo : filter_linear, repeat_disable;
uniform sampler2D ink_coverage : filter_nearest, repeat_disable;
uniform float coverage_tile_size;
uniform vec2 halo_radius;
uniform ivec2 composite_grid;
uniform bool glow_enabled = true;
uniform vec2 motion_trail = vec2(0.0);

varying vec4 tint;

bool shutter_overlaps_ink(vec2 lower, vec2 upper, vec2 pixel_size) {
	// Include the complete bloom kernel and the support of all linear filters.
	vec2 support = glow_enabled ? halo_radius + pixel_size * 5.0 : pixel_size;
	vec2 half_extent = abs(motion_trail) * 0.5 + support;
	vec2 tile_extent = pixel_size * coverage_tile_size;
	ivec2 last = textureSize(ink_coverage, 0) - ivec2(1);
	ivec2 start = clamp(ivec2(floor((lower - half_extent) / tile_extent)), ivec2(0), last);
	ivec2 end = clamp(ivec2(floor((upper + half_extent) / tile_extent)), ivec2(0), last);
	for (int y = start.y; y <= end.y; y++) {
		for (int x = start.x; x <= end.x; x++) {
			if (texelFetch(ink_coverage, ivec2(x, y), 0).r > 0.0) {
				return true;
			}
		}
	}
	return false;
}

void vertex() {
	tint = COLOR;
	if (length(motion_trail) > 0.003) {
		int tile = VERTEX_ID / 4;
		ivec2 cell = ivec2(tile % composite_grid.x, tile / composite_grid.x);
		vec2 lower = vec2(cell) / vec2(composite_grid);
		vec2 upper = vec2(cell + ivec2(1)) / vec2(composite_grid);
		if (!shutter_overlaps_ink(lower, upper, TEXTURE_PIXEL_SIZE)) {
			// Collapse all four vertices of a fully transparent tile.
			VERTEX = vec2(0.0);
		}
	}
}

void fragment() {
	vec4 ink = texture(TEXTURE, UV);
	vec3 glow = glow_enabled ? texture(halo, UV).rgb : vec3(0.0);
	float shutter = smoothstep(0.003, 0.043, length(motion_trail));
	if (shutter > 0.0) {
		// Match the camera's centred shutter. Sample premultiplied ink so glyph
		// edges stay soft, and integrate the halo along the same exposure.
		vec4 exposure = vec4(0.0);
		vec3 glow_exposure = vec3(0.0);
		vec2 pixel = TEXTURE_PIXEL_SIZE * 0.5;
		for (int i = 0; i < 32; i++) {
			float phase = float(i) / 31.0 - 0.5;
			vec2 tap = clamp(UV + motion_trail * phase, pixel, vec2(1.0) - pixel);
			exposure += texture(TEXTURE, tap);
		}
		if (glow_enabled) {
			for (int i = 0; i < 8; i++) {
				float phase = float(i) / 7.0 - 0.5;
				glow_exposure += texture(halo, clamp(UV + motion_trail * phase, pixel, vec2(1.0) - pixel)).rgb;
			}
		}
		ink = mix(ink, exposure / 32.0, shutter * 0.92);
		glow = mix(glow, glow_exposure / 8.0, shutter * 0.92);
	}
	float peak = max(glow.r, max(glow.g, glow.b));
	// Compress the bright end and preserve the opacity of the original glyph.
	glow *= (0.78 / (1.0 + peak * 4.0)) * (1.0 - ink.a);
	COLOR = vec4((ink.rgb + glow) * tint.rgb * tint.a, ink.a * tint.a);
}
