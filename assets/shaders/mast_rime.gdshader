shader_type spatial;
render_mode cull_disabled;

#include "res://assets/shaders/arctic_cloud_light.gdshaderinc"

uniform sampler2D paint : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D relief : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D orm : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D powder : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D crust : filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec3 finish;
uniform vec4 tint : source_color = vec4(1.0);
uniform float drift = 0.0;
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
uniform float snow_line = -1000.0;
#else
instance uniform float snow_line = -1000.0;
#endif
uniform sampler2D lamp_mask : source_color, hint_default_black;
uniform float lamp_strength = 0.0;
varying vec3 point_world;
varying vec3 face_world;

void vertex() {
	point_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	face_world = MODEL_NORMAL_MATRIX * NORMAL;
}

void fragment() {
	vec3 n = normalize(face_world) * (FRONT_FACING ? 1.0 : -1.0);
	// Oblique projection keeps frost legible on both uprights and platforms.
	vec2 at = (point_world.xz + point_world.y * vec2(0.63, -0.78)) / 2.4;
	if (drift > 0.0) {
		// Project each panel on its dominant plane so vertical faces keep round grains.
		vec3 axis = abs(n);
		at = (axis.y > max(axis.x, axis.z) ? point_world.xz :
			(axis.x > axis.z ? point_world.zy : point_world.xy)) / 2.4;
	}
	vec4 ice = texture(crust, at);
	float windward = max(dot(n.xz, vec2(-0.93, -0.37)), 0.0);
	float deposition = smoothstep(0.28, 0.94, n.y) * 0.94
		+ windward * smoothstep(-0.35, 0.24, n.y) * 0.48;
	float frost = smoothstep(0.08, 1.0, deposition + (ice.r - 0.5) * 0.55);
	// Broken patches on the windward side, continuous snow on horizontal lids.
	float grain = texture(crust, at * 2.4).g;
	float packed = smoothstep(0.06, 0.46, snow_line - point_world.y + grain * 0.58);
	float flecks = smoothstep(0.48, 0.7, grain + windward * 0.08);
	float glaze = (0.06 + 0.43 * flecks) * smoothstep(-0.45, 0.02, n.y);
	float rim = smoothstep(0.18, 0.72, n.y + windward * 0.39 + (grain - 0.5) * 0.85);
	frost = max(frost, drift * max(max(rim, packed), glaze));
	EMISSION = texture(lamp_mask, UV).rgb * vec3(1.0, 0.756, 0.503) * lamp_strength;
	vec3 metal = texture(orm, UV).rgb;
	ALBEDO = mix(tint.rgb * texture(paint, UV).rgb, texture(powder, at).rgb, frost);
	METALLIC = finish.x * metal.b * (1.0 - frost);
	ROUGHNESS = mix(finish.y * metal.g, ice.a, frost);
	NORMAL_MAP = texture(relief, UV).rgb;
	NORMAL_MAP_DEPTH = finish.z * (1.0 - frost);
	cloud_receiver_world = point_world;
	cloud_receiver_specular = SPECULAR;
}
