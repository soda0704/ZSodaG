#include "res://assets/shaders/arctic_cloud_field.gdshaderinc"

global uniform sampler3D arctic_cloud_density : filter_linear, repeat_enable;
global uniform vec4 arctic_cloud_weather;

// Test sunlight at three heights in the same volume visible overhead. The soft
// density ramp represents light passing through the edges of a cloud.
float cloud_sun_transmission(vec3 receiver, vec3 sun, float time) {
	if (arctic_cloud_weather.w <= 0.0 || sun.y <= 0.08 || receiver.y >= CLOUD_TOP) { return 1.0; }
	vec3 origin = receiver - cloud_advection(arctic_cloud_weather.xy, time);
	float entry = max((CLOUD_BASE - origin.y) / sun.y, 0.0);
	float last = (CLOUD_TOP - origin.y) / sun.y;
	float step_length = (last - entry) / 3.0;
	vec3 center = origin + sun * (entry + 1.5 * step_length);
	vec2 weather = cloud_weather(arctic_cloud_density, center.xz, arctic_cloud_weather.z);
	float density = 0.0;
	for (int sample_index = 0; sample_index < 3; sample_index++) {
		vec3 point = origin + sun * (entry + (float(sample_index) + 0.5) * step_length);
		density += cloud_density(arctic_cloud_density, point, weather.x, 0.041);
	}
	float opacity = 1.0 - exp(-density * weather.y * step_length * cloud_extinction(arctic_cloud_weather.z));
	return 1.0 - opacity * arctic_cloud_weather.w * smoothstep(0.08, 0.24, sun.y);
}

varying vec3 cloud_receiver_world;
varying float cloud_receiver_specular;

void light() {
	float cos_light = max(dot(NORMAL, LIGHT), 0.0);
	if (cos_light > 0.0 && abs(ATTENUATION) > 0.0001) {
		float transmission = 1.0;
		if (LIGHT_IS_DIRECTIONAL) {
			transmission = cloud_sun_transmission(cloud_receiver_world, mat3(INV_VIEW_MATRIX) * LIGHT, TIME);
		}
		vec3 illumination = LIGHT_COLOR * (ATTENUATION * transmission * cos_light);
		vec3 half_angle = normalize(LIGHT + VIEW);
		float cos_view = max(dot(NORMAL, VIEW), 0.0001);
		float cos_half_light = clamp(dot(half_angle, LIGHT), 0.0, 1.0);
		float diffuse_edge = 2.0 * ROUGHNESS * cos_half_light * cos_half_light - 0.5;
		float light_wrap = 1.0 + diffuse_edge * pow(1.0 - cos_light, 5.0);
		float view_wrap = 1.0 + diffuse_edge * pow(1.0 - cos_view, 5.0);
		DIFFUSE_LIGHT += illumination * (light_wrap * view_wrap / PI);

		// Schlick Fresnel, GGX distribution and height-correlated Smith visibility.
		float cos_half = clamp(dot(NORMAL, half_angle), 0.0, 1.0);
		float roughness_sq = max(ROUGHNESS * ROUGHNESS, 0.0025);
		float alpha_sq = roughness_sq * roughness_sq;
		float GGX = (cos_half * alpha_sq - cos_half) * cos_half + 1.0;
		float distribution = alpha_sq / max(PI * GGX * GGX, 0.000001);
		float visibility = 0.5 / max(cos_light * sqrt(cos_view * cos_view * (1.0 - alpha_sq) + alpha_sq)
			+ cos_view * sqrt(cos_light * cos_light * (1.0 - alpha_sq) + alpha_sq), 0.0001);
		vec3 base_reflectance = mix(vec3(0.16 * cloud_receiver_specular * cloud_receiver_specular), ALBEDO, METALLIC);
		float grazing = clamp(dot(base_reflectance, vec3(50.0 / 3.0)), METALLIC, 1.0);
		vec3 fresnel = mix(base_reflectance, vec3(grazing), pow(1.0 - cos_half_light, 5.0));
		SPECULAR_LIGHT += fresnel * illumination * (distribution * visibility * SPECULAR_AMOUNT);
	}
}
