shader_type spatial;
render_mode unshaded, fog_disabled, depth_draw_never, cull_disabled;

uniform sampler3D cloud_noise : filter_linear, repeat_enable;
uniform vec2 wind_direction = vec2(0.0);
uniform vec3 sun_direction = vec3(-0.74, 0.47, 0.48);
uniform vec3 solar_radiance = vec3(0.0);
uniform float sky_light = 0.0;
uniform int cloud_steps : hint_range(8, 16, 4) = 12;
uniform float storm_weight = 0.0;
uniform vec3 storm_color : source_color = vec3(0.73, 0.80, 0.88);

#include "res://assets/shaders/arctic_cloud_field.gdshaderinc"

const float CLOUD_RANGE = 6900.0;

// Sky++ (sorta), Ansol (CC0), is the reference for multi-scale density,
// optical depth along the sun ray, and directional scattering by droplets.
// https://godotshaders.com/shader/sky-sorta/
float directional_scatter(float cosine, float anisotropy) {
	float g2 = anisotropy * anisotropy;
	float path = 1.0 + g2 - 2.0 * anisotropy * cosine;
	return (1.0 - g2) / pow(path, 1.5);
}

float cloud_sunlight(vec3 point, float threshold, float density) {
	// Sparse samples resolve the lit edge and the shadow from deeper cloud.
	float optical_depth = density * 26.0;
	optical_depth += cloud_density(cloud_noise, point + sun_direction * 57.0, threshold, 0.028) * 85.0;
	optical_depth += cloud_density(cloud_noise, point + sun_direction * 196.0, threshold, 0.028) * 155.0;
	optical_depth += cloud_density(cloud_noise, point + sun_direction * 423.0, threshold, 0.028) * 235.0;
	return exp(-optical_depth * CLOUD_EXTINCTION * 3.5);
}

void vertex() {
	// Reverse-Z far plane leaves opaque world silhouettes in front of this pass.
	POSITION = vec4(VERTEX.xy, 0.0, 1.0);
}

void fragment() {
	if (sky_light <= 0.0 && max(max(solar_radiance.r, solar_radiance.g), solar_radiance.b) <= 0.0) { discard; }
	vec3 view_ray = (INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, 1.0, 1.0)).xyz;
	vec3 ray = normalize(mat3(INV_VIEW_MATRIX) * view_ray);
	if (ray.y < 0.034) { discard; }
	float entry = max((CLOUD_BASE - CAMERA_POSITION_WORLD.y) / ray.y, 0.0);
	float end = min((CLOUD_TOP - CAMERA_POSITION_WORLD.y) / ray.y, CLOUD_RANGE);
	float horizon = 1.0 - smoothstep(CLOUD_RANGE * 0.52, CLOUD_RANGE, entry);
	float backdrop = storm_weight * 0.58 * smoothstep(0.05, 0.40, ray.y);
	vec3 sky_tint = mix(vec3(0.48, 0.57, 0.68), storm_color * 0.76, storm_weight);
	vec3 color = vec3(0.0);
	float transmission = 1.0;

	if (entry < end && horizon > 0.0) {
		vec3 origin = CAMERA_POSITION_WORLD - cloud_advection(wind_direction, TIME);
		vec2 weather = cloud_weather(cloud_noise, (origin + ray * mix(entry, end, 0.46)).xz, storm_weight);
		float step_length = (end - entry) / float(cloud_steps);
		float extinction = cloud_extinction(storm_weight);
		float angular_offset = 0.50 + 0.06 * sin(dot(ray, vec3(73.0, 46.0, -57.0)));
		float cosine = dot(ray, sun_direction);
		float phase = min(2.4, 0.54 * directional_scatter(cosine, 0.54) + 0.46 * directional_scatter(cosine, -0.21));
		for (int i = 0; i < cloud_steps; i++) {
			float distance = entry + (float(i) + angular_offset) * step_length;
			vec3 point = origin + ray * distance;
			float envelope = cloud_height_profile(point.y);
			float body = cloud_density_at_height(cloud_noise, point, weather.x, 0.0, envelope);
			if (body <= 0.001 || (body - 0.006 * envelope) * weather.y <= 0.001) { continue; }
			// A second frequency erodes the edges while the low-frequency volume
			// keeps large banks coherent near the horizon.
			vec3 erosion_uv = vec3(point.z, point.y, -point.x) * CLOUD_SHAPE_SCALE * 4.6 + vec3(0.21, 0.47, 0.33);
			// Small curls travel faster than the bank; vertical mixing reshapes its edge.
			erosion_uv.xz -= vec2(wind_direction.y, -wind_direction.x) * TIME * 0.004;
			erosion_uv.y += 0.034 * sin(TIME * 0.094 + point.x * 0.002);
			float detail = textureLod(cloud_noise, erosion_uv, 0.0).r;
			float erosion = mix(0.006, 0.124, 1.0 - smoothstep(0.23, 0.74, detail));
			float density = max(body - erosion * envelope, 0.0) * weather.y;
			if (density <= 0.001) { continue; }

			float lit = 0.0;
			if (solar_radiance.x > 0.001) {
				lit = cloud_sunlight(point, weather.x, density);
			}
			float height = (point.y - CLOUD_BASE) / (CLOUD_TOP - CLOUD_BASE);
			vec3 diffuse_sky = sky_tint * sky_light * mix(0.21, 0.63, height) * mix(0.72, 1.0, lit);
			vec3 sunlight = solar_radiance * (0.060 + lit * phase * mix(0.74, 1.13, height));
			float core = smoothstep(0.015, 0.21, density);
			vec3 scattered = diffuse_sky * mix(vec3(1.0), vec3(0.74, 0.82, 0.92), core)
				+ sunlight * mix(1.08, 0.90, core);
			float opacity = 1.0 - exp(-step_length * density * extinction);
			color += transmission * opacity * scattered;
			transmission *= 1.0 - opacity;
			if (transmission < 0.035) { break; }
		}
	}

	// Far banks blend into the environment and share its light level.
	float cloud_opacity = (1.0 - transmission) * horizon;
	float overcast_opacity = (1.0 - cloud_opacity) * backdrop;
	vec3 overcast_light = storm_color * (0.62 * sky_light) + solar_radiance * 0.11;
	ALPHA = cloud_opacity + overcast_opacity;
	if (ALPHA <= 0.0) { discard; }
	ALBEDO = (color * horizon + overcast_light * overcast_opacity) / max(ALPHA, 0.001);
}
