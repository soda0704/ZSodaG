const float CLOUD_BASE = 490.0;
const float CLOUD_TOP = 1150.0;
const vec3 CLOUD_SHAPE_SCALE = vec3(0.00034, 0.00070, 0.00038);
const float CLOUD_EXTINCTION = 0.014;

float cloud_extinction(float storm) {
	return CLOUD_EXTINCTION * mix(1.68, 2.0, storm);
}

float cloud_shape(sampler3D density_map, vec3 point) {
	// Shear the upper banks without detaching projected shadows from the deck.
	float layer = (point.y - CLOUD_BASE) / (CLOUD_TOP - CLOUD_BASE);
	point.xz += vec2(154.0, 62.0) * layer * layer;
	return textureLod(density_map, point * CLOUD_SHAPE_SCALE, 0.0).r;
}

float cloud_height_profile(float y) {
	float height = (y - CLOUD_BASE) / (CLOUD_TOP - CLOUD_BASE);
	return smoothstep(0.0, 0.13, height) * (1.0 - smoothstep(0.45, 1.0, height));
}

vec2 cloud_weather(sampler3D density_map, vec2 point, float storm) {
	vec2 across = vec2(dot(point, vec2(0.86, 0.51)), dot(point, vec2(-0.51, 0.86)));
	float coverage = textureLod(density_map, vec3(across * 0.000139, 0.36), 0.0).r;
	return vec2(mix(0.588, 0.415, storm) - (coverage - 0.5) * 0.48,
		mix(0.42 + 0.58 * smoothstep(0.26, 0.64, coverage), 1.0, storm));
}

float cloud_density_at_height(sampler3D density_map, vec3 point, float threshold, float erosion, float envelope) {
	if (envelope <= 0.0) { return 0.0; }
	float body = cloud_shape(density_map, point);
	float height_bias = mix(0.18, 0.0, envelope);
	return max(body - threshold - erosion - height_bias, 0.0) * envelope;
}

float cloud_density(sampler3D density_map, vec3 point, float threshold, float erosion) {
	return cloud_density_at_height(density_map, point, threshold, erosion, cloud_height_profile(point.y));
}

vec3 cloud_advection(vec2 flow_axis, float time) {
	return vec3(flow_axis.x, 0.0, flow_axis.y) * time * 11.0;
}
