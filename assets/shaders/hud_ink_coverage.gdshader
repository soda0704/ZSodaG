shader_type canvas_item;
render_mode unshaded, blend_disabled;

uniform sampler2D source : filter_nearest, repeat_disable;
uniform int tile_size;

void fragment() {
	ivec2 first = ivec2(FRAGCOORD.xy) * tile_size;
	ivec2 end = min(first + ivec2(tile_size), textureSize(source, 0));
	float occupied = 0.0;
	for (int y = first.y; y < end.y && occupied == 0.0; y++) {
		for (int x = first.x; x < end.x; x++) {
			vec4 ink = texelFetch(source, ivec2(x, y), 0);
			if (any(greaterThan(ink, vec4(0.0)))) {
				occupied = 1.0;
				break;
			}
		}
	}
	COLOR = vec4(occupied, 0.0, 0.0, 1.0);
}
