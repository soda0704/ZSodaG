shader_type spatial;
render_mode unshaded, fog_disabled, depth_draw_never, depth_test_disabled, cull_disabled;
uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;
uniform vec3 clear_min[9];
uniform vec3 clear_max[9];
uniform mat4 base_inverse;
uniform float visibility_distance = 22.8;
uniform vec3 storm_color : source_color = vec3(0.73,0.80,0.88);
uniform float ground_height = -1000.0;
uniform float gust = 0.0;
uniform float strength = 1.0;
uniform float diffuse_weather_light = 1.0;
uniform vec2 wind_direction = vec2(0.94, 0.34);
uniform vec4 lamp_position_radius[4];
uniform vec4 lamp_color_energy[4];
uniform int lamp_count = 0;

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
  float illuminated_air = smoothstep(-0.64, 0.52, (surface_distance - along_ray) / radius);
  float transmitted = exp(-along_ray / mix(67.0, 40.0, gust));
  float glow = (exp(-spread * 2.8) * 0.82 + exp(-spread * 0.77) * 0.18);
  scatter += lamp_color_energy[i].rgb * (glow * illuminated_air * transmitted * lamp_color_energy[i].a);
 }
 return scatter;
}

void vertex() { POSITION = vec4(VERTEX.xy, 1.0, 1.0); }
void fragment() {
 float depth = textureLod(depth_texture, SCREEN_UV, 0.0).r;
 vec4 view = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, depth, 1.0);
 vec3 world = (INV_VIEW_MATRIX * vec4(view.xyz / view.w, 1.0)).xyz;
 vec3 origin = (base_inverse * vec4(CAMERA_POSITION_WORLD,1.0)).xyz;
 vec3 target = (base_inverse * vec4(world,1.0)).xyz;
 float distance_to_surface = min(length(target-origin), 150.0);
 vec3 direction = normalize(target-origin);
 vec3 safe_direction = mix(vec3(0.00001), direction, greaterThan(abs(direction),vec3(0.00001)));
 vec2 intervals[9];
 int count=0;
 for (int i=0;i<9;i++) {
  vec3 a=(clear_min[i]-origin)/safe_direction;
  vec3 b=(clear_max[i]-origin)/safe_direction;
  vec3 lo=min(a,b); vec3 hi=max(a,b);
  float enter=max(max(max(lo.x,lo.y),lo.z),0.0);
  float exit_distance=min(min(min(hi.x,hi.y),hi.z),distance_to_surface);
  if (enter<exit_distance) {
   int slot=count;
   while (slot>0) {
    if (intervals[slot-1].x<=enter) { break; }
    intervals[slot]=intervals[slot-1];
    slot--;
   }
   intervals[slot]=vec2(enter,exit_distance);
   count++;
  }
 }

 float covered=0.0;float end=0.0;
 for(int i=0;i<count;i++) { covered+=max(0.0,intervals[i].y-max(end,intervals[i].x));end=max(end,intervals[i].y); }
 float outdoors=max(0.0,distance_to_surface-covered);
 // Underground cave and lower floors keep their existing atmosphere.
 if(origin.y < -8.0 && target.y < -8.0) outdoors=0.0;
 // Broad wind-driven bands in world space, sampled along the exposed sightline.
 vec3 midpoint = mix(world, CAMERA_POSITION_WORLD, 0.58);
 vec2 across_wind = vec2(-wind_direction.y, wind_direction.x);
 float drift = dot(midpoint.xz, wind_direction) * 0.19 - TIME * mix(0.69, 1.32, gust);
 float crosswind = dot(midpoint.xz, across_wind) * 0.28;
 float bands = smoothstep(-0.55, 0.95, sin(drift + sin(crosswind) * 1.28) * 0.69
  + sin(0.58 * drift - crosswind * 0.61) * 0.31);
 float ground_fog = exp(-max(midpoint.y - ground_height, 0.0) * 0.67);
 float density = 1.0 + ground_fog * mix(0.10, 0.29, gust) * bands;
 // Keep a little contrast beyond the near snow curtain between gusts.
 // The remaining transmission falls off with distance, including at the horizon.
 float snow_curtain = smoothstep(mix(4.0, 3.2, gust), visibility_distance, outdoors * density);
 float distant_haze = 1.0 - exp(-max(outdoors - visibility_distance, 0.0) / (visibility_distance * 1.15));
 float curtain_weight = mix(0.9, 0.995, gust);
 float fog = mix(distant_haze, snow_curtain, curtain_weight) * strength;
 float elevation = smoothstep(-0.3, 0.45, direction.y);
 vec3 low_color = storm_color * vec3(0.76, 0.82, 0.89);
 vec3 sky_color = storm_color * vec3(0.88, 0.92, 0.97);
 ALBEDO = mix(low_color, sky_color, elevation) * diffuse_weather_light;
 if (fog > 0.001 && lamp_count > 0) {
  ALBEDO += lamp_scatter(CAMERA_POSITION_WORLD, normalize(world - CAMERA_POSITION_WORLD), distance_to_surface);
 }
 // Distant clouds stay visible only above the horizon. Terrain and props retain
 // the authored visibility, including objects behind a transparent window.
 if (depth <= 0.000002) {
  fog *= 1.0 - mix(0.58, 0.42, gust) * smoothstep(0.14, 0.46, direction.y);
 }
 ALPHA = fog;
}
