shader_type spatial;
uniform sampler2D snow_color : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D ice_detail : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D snow_normal : hint_normal, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D ice_normal : hint_normal, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D ice_roughness : repeat_enable, filter_linear_mipmap_anisotropic;
uniform float formation_height=2.0;
varying vec3 world_position;
varying vec3 world_normal;
varying float local_height;
void vertex(){world_position=(MODEL_MATRIX*vec4(VERTEX,1.0)).xyz;world_normal=MODEL_NORMAL_MATRIX*NORMAL;local_height=VERTEX.y;}
void fragment() {
 vec3 n=normalize(world_normal);
 vec3 eye=normalize(CAMERA_POSITION_WORLD-world_position);
 vec3 ray=refract(-eye,n,0.763);
 vec3 weights=pow(abs(n),vec3(5.0));
 weights/=max(dot(weights,vec3(1.0)),.001);
 vec3 p=world_position*.38;
 // The fracture plane is below the polished skin. The normal stays on the surface.
 vec3 under=p+ray*.048;
 float vein=dot(weights,vec3(texture(ice_detail,under.zy).r,texture(ice_detail,under.xz).r,texture(ice_detail,under.xy).r));
 float fissure=smoothstep(.04,.44,vein);
 float rim=pow(1.-clamp(dot(n,eye),0.,1.),4.);
 float h=clamp(local_height/max(formation_height,.1),0.,1.);
 vec3 body=mix(vec3(.025,.107,.15),vec3(.24,.54,.61),smoothstep(.04,.94,h));
 body=mix(body,vec3(.68,.85,.9),fissure*.74+rim*.22);
 vec2 top=world_position.xz/2.4;
 vec4 detail=texture(snow_normal,top);
 float drift=dot(n.xz,vec2(-.93,-.37))*.13+(detail.r-.5)*.35;
 float powder=smoothstep(.63,.93,n.y+drift)*smoothstep(.23,.77,h);
 vec2 uv=weights.y>.5?p.xz:(weights.x>weights.z?p.zy:p.xy);
 vec2 ice_xy=(texture(ice_normal,uv).rg-.5)*.38;
 vec3 perturb=vec3(ice_xy,0.)*weights.z+vec3(ice_xy.x,0.,ice_xy.y)*weights.y+vec3(0.,ice_xy.y,ice_xy.x)*weights.x;
 vec3 snow_n=vec3(detail.r-.5,0.,.5-detail.g);
 NORMAL=normalize(mat3(VIEW_MATRIX)*(n+mix(perturb,snow_n,powder)));
 ALBEDO=mix(body,texture(snow_color,top).rgb*vec3(.94,.97,1.),powder);
 ROUGHNESS=mix(.13+.34*texture(ice_roughness,uv).r,clamp(detail.a,.68,.94),powder);
 SPECULAR=mix(.4,.21,powder);
}
