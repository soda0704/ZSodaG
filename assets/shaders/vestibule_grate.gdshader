shader_type spatial;

uniform sampler2D powder_color : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D powder_detail : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;

varying vec3 grate_point;
varying float top;

float grit(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

float deposits(vec2 position) {
	vec2 cell = floor(position);
	vec2 f = fract(position);
	vec2 weight = f * f * (3.0 - 2.0 * f);
	return mix(mix(grit(cell), grit(cell + vec2(1.0, 0.0)), weight.x),
		mix(grit(cell + vec2(0.0, 1.0)), grit(cell + vec2(1.0)), weight.x), weight.y);
}

void vertex() {
	grate_point = VERTEX;
	top = float(NORMAL.y > 0.85);
}

void fragment() {
	vec2 p = grate_point.xz;
	float border = min(1.2 - abs(p.x), 0.9 - abs(p.y));
	vec2 cells = p * vec2(11.0, 6.0);
	vec2 cell_edge = abs(fract(cells) - 0.5);
	vec2 seam_width = clamp(fwidth(cells), vec2(0.024), vec2(0.3));
	vec2 gaps = smoothstep(vec2(0.37, 0.458) - seam_width, vec2(0.37, 0.458) + seam_width, cell_edge);
	float recess = max(gaps.x, gaps.y) * smoothstep(0.022, 0.059, border) * top;
	float wear = deposits(p * vec2(8.0, 13.0));
	vec3 rubber_steel = mix(vec3(0.132, 0.143, 0.153), vec3(0.224, 0.235, 0.244), wear);
	ALBEDO = mix(rubber_steel, vec3(0.035, 0.041, 0.046), recess * 0.79);
	METALLIC = mix(0.41, 0.19, recess);
	ROUGHNESS = mix(0.58, 0.85, recess);
	AO = mix(1.0, 0.72, recess);

	// The grid is a boot scraper: windblown snow sits in the first rows and in the corners.
	float depth = p.x + 1.2;
	float drift = 1.0 - smoothstep(0.12, 0.72, depth + 0.14 * sin(p.y * 5.2));
	float along_jamb = smoothstep(0.12, 0.61, abs(p.y + 0.036));
	float irregular = deposits(p * vec2(12.0, 17.0)) * 0.67 + deposits(p * 43.0) * 0.33;
	float deposit = drift * (0.33 + 0.57 * along_jamb) + 0.15 * recess * (1.0 - smoothstep(0.5, 1.08, depth));
	float snow = smoothstep(0.39, 0.56, irregular + deposit - 0.39) * smoothstep(0.0, 0.055, border) * 0.92 * top;
	float damp = smoothstep(0.03, 0.12, depth) * (1.0 - smoothstep(0.46, 1.40, depth));
	damp *= (1.0 - along_jamb * 0.75) * (1.0 - recess) * top * smoothstep(0.30, 0.67, irregular);
	ALBEDO *= 1.0 - 0.17 * damp;
	ROUGHNESS = mix(ROUGHNESS, 0.33, damp);
	vec4 grain = texture(powder_detail, p * 1.76 + vec2(0.19, 0.44));
	vec3 snow_color = texture(powder_color, p * 1.76 + vec2(0.19, 0.44)).rgb * vec3(0.92, 0.95, 1.0);
	ALBEDO = mix(ALBEDO, snow_color, snow);
	METALLIC *= 1.0 - snow;
	ROUGHNESS = mix(ROUGHNESS, grain.a, snow);
	NORMAL_MAP = mix(vec3(0.5, 0.5, 1.0), grain.rgb, snow);
	NORMAL_MAP_DEPTH = 0.52;
}
