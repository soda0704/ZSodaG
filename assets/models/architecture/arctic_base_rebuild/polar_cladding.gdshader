shader_type spatial;

#include "res://assets/shaders/arctic_cloud_light.gdshaderinc"

uniform sampler2D color_map : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D roughness_map : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_map : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec2 normal_repeat = vec2(1.0);
uniform vec2 normal_offset = vec2(0.0);
uniform float normal_depth : hint_range(0.0, 1.0) = 0.42;
uniform float metalness : hint_range(0.0, 1.0) = 0.0;
uniform bool facade_dust = false;

uniform bool roof_snow = false;
uniform sampler2D snow_color : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D snow_detail : filter_linear_mipmap_anisotropic, repeat_enable;
varying vec3 shell_normal;
varying vec3 shell_position;

float hash_cell(vec3 cell) {
	cell = fract(cell * 0.1031);
	cell += dot(cell, cell.yzx + 33.33);
	return fract((cell.x + cell.y) * cell.z);
}

float streak_noise(vec3 position) {
	vec3 cell = floor(position);
	vec3 weight = fract(position);
	weight = weight * weight * (3.0 - 2.0 * weight);
	float bottom = mix(
		mix(hash_cell(cell), hash_cell(cell + vec3(1, 0, 0)), weight.x),
		mix(hash_cell(cell + vec3(0, 0, 1)), hash_cell(cell + vec3(1, 0, 1)), weight.x),
		weight.z);
	cell.y += 1.0;
	float top = mix(
		mix(hash_cell(cell), hash_cell(cell + vec3(1, 0, 0)), weight.x),
		mix(hash_cell(cell + vec3(0, 0, 1)), hash_cell(cell + vec3(1, 0, 1)), weight.x),
		weight.z);
	return mix(bottom, top, weight.y);
}

void vertex() {
	shell_normal = normalize(MODEL_NORMAL_MATRIX * NORMAL);
	shell_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec3 color = texture(color_map, UV).rgb;
	// glTF packs roughness in the green channel.
	float roughness = texture(roughness_map, UV).g;
	if (facade_dust) {
		vec3 p = shell_position;
		float runoff = streak_noise(p * vec3(3.9, 0.42, 3.9));
		float grainy = streak_noise(p * vec3(14.0, 7.0, 14.0));
		float patch = streak_noise(p * vec3(0.82, 0.54, 0.82));
		float splash = 1.0 - smoothstep(0.28, 1.90, p.y);
		float dust = smoothstep(0.44, 0.78, runoff * 0.52 + patch * 0.34 + grainy * 0.14);
		float fastener_runoff = smoothstep(0.58, 0.83, runoff) * smoothstep(0.41, 0.72, patch);
		dust = clamp(dust * (0.32 + 0.46 * splash) + fastener_runoff * 0.22, 0.0, 0.68);
		vec3 enamel = mix(color * 1.18, vec3(0.48, 0.52, 0.55), 0.15);
		vec3 sediment = mix(vec3(0.13, 0.14, 0.15), vec3(0.23, 0.21, 0.18), splash);
		color = mix(enamel, sediment, dust);
		roughness = mix(roughness, 0.84, dust);
		// Frost gathers below the flashing and in sheltered seams at the plinth.
		float rim = smoothstep(5.56, 6.42, p.y + 0.36 * (patch - 0.5)) * (1.0 - smoothstep(6.42, 6.78, p.y));
		float rime = (rim * 0.53 + splash * 0.36) * smoothstep(0.28, 0.72, 0.54 * patch + 0.26 * grainy + 0.20 * runoff);
		color = mix(color, vec3(0.56, 0.63, 0.70), rime);
		roughness = mix(roughness, 0.82, rime);
	}
	ALBEDO = color * 1.18;
	ROUGHNESS = roughness;
	METALLIC = metalness;
	NORMAL_MAP = texture(normal_map, UV * normal_repeat + normal_offset).rgb;
	NORMAL_MAP_DEPTH = normal_depth;
	if (roof_snow) {
		vec2 p = shell_position.xz;
		vec2 drift = vec2(dot(p, vec2(0.90, 0.44)), dot(p, vec2(-0.44, 0.90)));
		float wind = 0.70 * streak_noise(vec3(drift.x * 0.12, 0.2, drift.y * 0.44))
			+ 0.30 * streak_noise(vec3(drift.x * 0.46, 1.7, drift.y * 1.15));
		float join = 1.0 - smoothstep(0.6, 3.8, abs(max(abs(p.x), abs(p.y)) - 9.5));

		vec4 grain = texture(snow_detail, p / 2.4);
		vec4 scan = texture(snow_color, p / 2.4);
		float deposit = wind + 0.14 * join + (grain.g - 0.5) * 0.32 - (1.0 - scan.a) * 0.14;
		float cover = smoothstep(0.17, 0.61, deposit) * smoothstep(0.15, 0.76, shell_normal.y);
		ALBEDO = mix(ALBEDO, scan.rgb * mix(vec3(0.84, 0.90, 0.96), vec3(1.0), cover), cover);
		ROUGHNESS = mix(ROUGHNESS, grain.a, cover);
		METALLIC *= 1.0 - cover;
		NORMAL_MAP = mix(NORMAL_MAP, grain.rgb, cover);
		NORMAL_MAP_DEPTH = mix(normal_depth, 0.65, cover);
	}
	cloud_receiver_world = shell_position;
	cloud_receiver_specular = SPECULAR;
}
