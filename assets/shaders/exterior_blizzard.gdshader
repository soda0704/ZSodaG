shader_type spatial;
render_mode unshaded, fog_disabled, depth_draw_never, depth_test_disabled, cull_disabled;
uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;
uniform vec3 clear_min[9];
uniform vec3 clear_max[9];
uniform vec3 clear_bounds_min;
uniform vec3 clear_bounds_max;
uniform mat4 base_inverse;
uniform float visibility_distance = 22.8;
uniform vec3 storm_color : source_color = vec3(0.73,0.80,0.88);
uniform float ground_height = -1000.0;
uniform float gust = 0.0;
uniform float drift_phase = 0.0;
uniform float strength = 1.0;
uniform float diffuse_weather_light = 1.0;
uniform vec2 wind_direction = vec2(0.94, 0.34);
uniform vec4 lamp_position_radius[20];
uniform vec4 lamp_color_energy[20];
uniform int lamp_count = 0;

vec2 intersect_room(vec3 origin, vec3 inverse_direction, vec3 lower, vec3 upper, float distance_limit) {
 vec3 a = (lower - origin) * inverse_direction;
 vec3 b = (upper - origin) * inverse_direction;
 vec3 low = min(a, b);
 vec3 high = max(a, b);
 return vec2(max(max(max(low.x, low.y), low.z), 0.0),
             min(min(min(high.x, high.y), high.z), distance_limit));
}

vec3 lamp_scatter(vec3 camera, vec3 ray, float surface_distance) {
 vec3 scatter = vec3(0.0);
 for (int i = 0; i < lamp_count; i++) {
  vec3 offset = lamp_position_radius[i].xyz - camera;
  float along_ray = dot(offset, ray);
  if (along_ray <= 0.0 || along_ray > surface_distance + lamp_position_radius[i].w) { continue; }
  float radius = lamp_position_radius[i].w * (1.0 + along_ray * 0.007);
  vec3 lateral = offset - ray * along_ray;
  float spread = dot(lateral, lateral) / (radius * radius);
  if (spread > 8.0) { continue; }
  // Integrate over the illuminated pocket of air, clipped at the visible surface.
  float illuminated_air = smoothstep(-0.3, 0.08, (surface_distance - along_ray) / radius);
  illuminated_air *= smoothstep(0.0, 3.5, along_ray);
  float transmitted = exp(-along_ray / mix(67.0, 40.0, gust));
  float glow = (exp(-spread * 8.0) * 0.74 + exp(-spread * 1.42) * 0.44 + exp(-spread * 0.60) * 0.09);
  scatter += lamp_color_energy[i].rgb * (glow * illuminated_air * transmitted * lamp_color_energy[i].a);
 }
 return scatter;
}

void vertex() { POSITION = vec4(VERTEX.xy, 1.0, 1.0); }
void fragment() {
 float depth = textureLod(depth_texture, SCREEN_UV, 0.0).r;
 vec4 view = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, depth, 1.0);
 vec3 world_offset = mat3(INV_VIEW_MATRIX) * (view.xyz / view.w);
 vec3 origin = (base_inverse * vec4(CAMERA_POSITION_WORLD,1.0)).xyz;
 vec3 local_offset = mat3(base_inverse) * world_offset;
 float distance_to_surface = min(length(local_offset), 150.0);
 float curtain_start = mix(4.0, 3.2, gust);
 // Density never exceeds 1.29. The full curtain near the lens is transparent.
 if (distance_to_surface * 1.29 <= curtain_start || (origin.y < -8.0 && origin.y + local_offset.y < -8.0)) {
  discard;
 }
 vec3 direction = normalize(local_offset);
 vec3 safe_direction = mix(vec3(0.00001), direction, greaterThan(abs(direction),vec3(0.00001)));
 vec3 inverse_direction = 1.0 / safe_direction;
 float covered = 0.0;
 vec2 bounds = intersect_room(origin, inverse_direction, clear_bounds_min, clear_bounds_max, distance_to_surface);
 if (bounds.x < bounds.y) {
  vec2 intervals[9];
  int count = 0;
  for (int i = 0; i < 9; i++) {
   vec2 segment = intersect_room(origin, inverse_direction, clear_min[i], clear_max[i], distance_to_surface);
   if (segment.x < segment.y) {
    int slot = count;
    while (slot > 0) {
     if (intervals[slot - 1].x <= segment.x) { break; }
     intervals[slot] = intervals[slot - 1];
     slot--;
    }
    intervals[slot] = segment;
    count++;
   }
  }
  float end = 0.0;
  for (int i = 0; i < count; i++) {
   covered += max(0.0, intervals[i].y - max(end, intervals[i].x));
   end = max(end, intervals[i].y);
  }
 }
 float outdoors = max(0.0, distance_to_surface - covered);
 if (outdoors * 1.29 <= curtain_start) { discard; }
 // Broad wind-driven bands in world space, sampled along the exposed sightline.
 vec3 ray = normalize(world_offset);
 vec3 midpoint = CAMERA_POSITION_WORLD + ray * (distance_to_surface * 0.42);
 vec2 across_wind = vec2(-wind_direction.y, wind_direction.x);
 float drift = dot(midpoint.xz, wind_direction) * 0.19 - drift_phase;
 float crosswind = dot(midpoint.xz, across_wind) * 0.28;
 float bands = smoothstep(-0.55, 0.95, sin(drift + sin(crosswind) * 1.28) * 0.69
  + sin(0.58 * drift - crosswind * 0.61) * 0.31);
 float ground_fog = exp(-max(midpoint.y - ground_height, 0.0) * 0.67);
 // Narrow spindrift filaments travel inside broader, slower gust fronts.
 float ribbon = smoothstep(-0.4, 0.85, sin(crosswind * 4.7 + drift * 0.72 + bands * 2.1));
 float density = mix(0.91, 1.0, bands) + ground_fog * mix(0.10, 0.23, gust) * bands * (0.45 + 0.55 * ribbon);
 // Keep a little contrast beyond the near snow curtain between gusts.
 // The remaining transmission falls off with distance, including at the horizon.
 float path = max(outdoors * density - curtain_start, 0.0) / max(visibility_distance - curtain_start, 1.0);
 float snow_curtain = 1.0 - exp(-3.65 * path * path);
 float distant_haze = 1.0 - exp(-max(outdoors - visibility_distance, 0.0) / (visibility_distance * 1.15));
 float curtain_weight = mix(0.9, 0.995, gust);
 float fog = mix(distant_haze, snow_curtain, curtain_weight) * strength;
 // Above the blowing snow, clear air exposes raised silhouettes between gusts.
 // Rays along the ground still pass through the full near-surface snow curtain.
 float rise = smoothstep(0.018, 0.14, ray.y);
 float above_drift = 1.0 - ground_fog;
 float opening = rise * above_drift * smoothstep(16.0, 40.0, outdoors);
 opening *= (1.0 - smoothstep(0.10, 0.76, gust)) * mix(0.91, 0.64, bands);
 float high_haze = 1.0 - exp(-outdoors / 51.0);
 fog = mix(fog, high_haze * strength, opening);
 float elevation = smoothstep(-0.3, 0.45, direction.y);
 vec3 low_color = storm_color * vec3(0.79, 0.84, 0.895);
 vec3 sky_color = storm_color * vec3(0.88, 0.92, 0.97);
 // Fade local structure before the horizon to avoid projecting stripes onto the sky.
 float local_weight = (1.0 - smoothstep(visibility_distance * 0.65, visibility_distance * 1.65, distance_to_surface)) * (1.0 - smoothstep(0.02, 0.32, ray.y));
 float veil = 0.94 + local_weight * ((bands - 0.5) * 0.09 + 0.045 * ribbon * ground_fog);
 ALBEDO = mix(low_color, sky_color, elevation) * diffuse_weather_light * veil;

 // Distant clouds stay visible only above the horizon. Terrain and props retain
 // the authored visibility, including objects behind a transparent window.
 if (distance_to_surface > 60.0) {
  fog *= 1.0 - mix(0.54, 0.28, gust) * smoothstep(mix(0.14, 0.36, gust), 0.65, direction.y) * smoothstep(60.0, 150.0, distance_to_surface);
 }
 // Scattering depends on the path to the lamp, not on the distant sky behind it.
 if (lamp_count > 0) {
  vec3 air = lamp_scatter(CAMERA_POSITION_WORLD, ray, distance_to_surface);
  ALBEDO += air * strength * mix(0.42, 0.56, gust) / max(fog, 0.12);
 }
 ALPHA = fog;
}
