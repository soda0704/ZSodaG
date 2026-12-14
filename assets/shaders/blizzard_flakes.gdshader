shader_type spatial;
render_mode cull_disabled, depth_draw_never;
uniform float opacity = 0.65;
uniform vec3 flake_color : source_color = vec3(0.94, 0.97, 1.0);
uniform vec3 haze_color : source_color = vec3(0.73,0.80,0.88);
uniform float diffuse_weather_light = 1.0;
uniform mat4 base_inverse;
uniform vec3 clear_min[9];
uniform vec3 clear_max[9];
uniform vec3 clear_bounds_min;
uniform vec3 clear_bounds_max;
uniform mat4 threshold_inverse;
uniform float threshold_openness = 0.0;
uniform float threshold_gust = 0.0;
varying flat float flake_seed;
varying flat float camera_distance;
varying flat float weather_mask;

float particle_exposure(vec3 point) {
 vec3 p = (base_inverse * vec4(point, 1.0)).xyz;
 bool inside = p.y < -8.0;
 if (!inside && all(greaterThan(p, clear_bounds_min)) && all(lessThan(p, clear_bounds_max))) {
  for (int i = 0; i < 9; i++) {
   if (all(greaterThan(p, clear_min[i])) && all(lessThan(p, clear_max[i]))) {
    inside = true;
    break;
   }
  }
 }
 if (!inside) { return 1.0; }
 if (threshold_openness <= 0.01) { return 0.0; }
 vec3 sill = (threshold_inverse * vec4(point, 1.0)).xyz;
 float width = abs(sill.x - 0.16 * max(sill.z, 0.0));
 float slit = 0.78 * threshold_openness;
 float throat = 1.0 - smoothstep(slit * 0.64, slit, width);
 float penetration = mix(0.78, 1.46, threshold_gust);
 float floorward = smoothstep(0.015, 0.09, sill.y) * (1.0 - smoothstep(0.18, 0.53, sill.y));
 float inward = smoothstep(-0.2, 0.0, sill.z) * (1.0 - smoothstep(0.15, penetration, sill.z));
 return throat * floorward * inward * threshold_openness * mix(0.43, 0.82, threshold_gust);
}

void vertex() {
 vec3 world_point=MODEL_MATRIX[3].xyz;
 flake_seed=INSTANCE_CUSTOM.w;
 vec3 center=(VIEW_MATRIX*vec4(world_point,1.0)).xyz;
 camera_distance=length(center);
 weather_mask = particle_exposure(world_point);
 vec3 velocity=INSTANCE_CUSTOM.xyz;
 vec3 motion=(VIEW_MATRIX*vec4(velocity/16.0,0.0)).xyz;
 vec2 projected=motion.xy+center.xy*motion.z/max(-center.z,0.5);
 float speed=length(projected);
 vec2 along=speed>0.001?projected/speed:vec2(1.0,0.0);
 vec2 across=vec2(-along.y,along.x);
 float close=1.0-smoothstep(0.7,3.5,camera_distance);
 float powder=1.0-smoothstep(0.72,0.85,flake_seed);
 float size=mix(1.2,0.35+flake_seed*0.4,powder);
 float exposure=clamp(speed*mix(1.12,0.62,flake_seed),0.24,1.85);
 // Compact snow grains acquire short exposure trails and soft near-lens defocus.
 float width=mix(0.78,1.65,close);
 vec2 offset=along*VERTEX.x*exposure+across*VERTEX.y*width;
 float scale=length(MODEL_MATRIX[0].xyz)*size;
 MODELVIEW_MATRIX=VIEW_MATRIX*mat4(INV_VIEW_MATRIX[0],INV_VIEW_MATRIX[1],INV_VIEW_MATRIX[2],MODEL_MATRIX[3]);
 VERTEX.xy=offset*scale;
}
void fragment() {
 if (weather_mask <= 0.0 || camera_distance <= 0.12 || camera_distance >= 20.0) { discard; }
 vec2 q=(UV-0.5)*2.0;
 float centerline=sin(q.x*3.0+flake_seed*23.0)*0.08;
 float profile=(q.y-centerline)*mix(2.8,1.85,flake_seed);
 float cross_section=exp(-profile*profile);
 float envelope=smoothstep(-1.0,-0.18,q.x)*(1.0-smoothstep(0.35,1.0,q.x));
 float shape=cross_section*envelope;
 float near_fade=smoothstep(0.18,0.78,camera_distance);
 float far_fade=1.0-smoothstep(9.0,20.0,camera_distance);
 float brightness=mix(0.62,0.94,flake_seed)*(1.0-0.43*(1.0-smoothstep(0.3,2.4,camera_distance)));
 vec3 snow=mix(flake_color,haze_color,smoothstep(3.0,17.0,camera_distance));
 ALBEDO=snow*0.16;
 EMISSION=snow*mix(0.65,0.95,1.0-smoothstep(1.0,6.0,camera_distance))*diffuse_weather_light;
 ROUGHNESS=1.0;
 ALPHA=weather_mask*shape*opacity*near_fade*far_fade*brightness;
}
void light() {
 if (!LIGHT_IS_DIRECTIONAL) {
  vec3 incident = LIGHT_COLOR * ATTENUATION;
  DIFFUSE_LIGHT += 0.12 * incident / (1.0 + 0.18 * incident);
 }
}
