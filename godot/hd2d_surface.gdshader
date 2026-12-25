shader_type spatial;
render_mode cull_disabled, depth_draw_opaque, diffuse_burley, specular_schlick_ggx;

#include "res://pixel_relief.gdshaderinc"
#include "res://scene_focus.gdshaderinc"

uniform sampler2D tiles : source_color, hint_default_white, filter_nearest, repeat_disable;
uniform sampler2D pbr_normal : hint_normal, filter_nearest, repeat_disable;
uniform sampler2D pbr_orm : filter_nearest, repeat_disable;
uniform bool pbr_enabled = false;
uniform bool pixel_normals = false;
uniform bool outdoor_relief = false;
uniform bool subdue_plinth = false;
uniform int cave_material = 0;
uniform bool ground_surface = false;
uniform float pixel_light = 0.0;
uniform vec3 sky_projection = vec3(0.0);
uniform bool atlas_floor = false;
uniform float shallow_motion = 0.0;
uniform sampler2D shallow_slots : filter_nearest, repeat_disable;
uniform bool contact_enabled = false;
uniform sampler2D contact_field : filter_linear, repeat_disable;
uniform vec3 contact_origin;
uniform vec2 contact_inverse_size;
uniform bool peek_enabled = false;
uniform float peek_yaw = 0.0;
uniform vec3 reveal_center = vec3(-1000.0, -1000.0, 0.0);
uniform float reveal_radius = 0.0;
instance uniform bool canopy = false;
instance uniform float neighbor_softness = 0.0;
varying float height_fraction;
varying flat float camera_pass;
varying float local_height;

void vertex() {
	height_fraction = UV2.x;
	camera_pass = distance(INV_VIEW_MATRIX[3].xyz, MAIN_CAM_INV_VIEW_MATRIX[3].xyz) < 0.02 ? 1.0 : 0.0;
	if (peek_enabled && abs(peek_yaw) > 0.0001) {
		float dx = (COLOR.a - 0.5) * 4.0;
		float c = cos(peek_yaw);
		float s = sin(peek_yaw);
		VERTEX.x += dx * (c - 1.0);
		VERTEX.z -= dx * s;
		NORMAL.xz = vec2(NORMAL.x * c + NORMAL.z * s, -NORMAL.x * s + NORMAL.z * c);
		TANGENT.xz = vec2(TANGENT.x * c + TANGENT.z * s, -TANGENT.x * s + TANGENT.z * c);
		BINORMAL.xz = vec2(BINORMAL.x * c + BINORMAL.z * s, -BINORMAL.x * s + BINORMAL.z * c);
	}
	float wind = TIME * 1.53 + VERTEX.x * 0.51 + VERTEX.z * 0.31;
	if (!ground_surface) {
		VERTEX.xz += UV2.y * vec2(sin(wind) + 0.25 * sin(wind * 1.91), cos(wind * 0.83) * 0.47);
	}
	local_height = VERTEX.y;
}

void fragment() {
	LIGHT_VERTEX = VERTEX + pixel_light * texel_light_offset(VERTEX, UV * vec2(textureSize(tiles, 0)));
	vec4 pixel = texture(tiles, UV);
	if (pixel.a < 0.5) {
		discard;
	}
	if (neighbor_softness > 0.0) {
		vec2 step_uv = 1.75 / vec2(textureSize(tiles, 0));
		vec4 left = texture(tiles, UV - vec2(step_uv.x, 0.0));
		vec4 right = texture(tiles, UV + vec2(step_uv.x, 0.0));
		vec4 up = texture(tiles, UV - vec2(0.0, step_uv.y));
		vec4 down = texture(tiles, UV + vec2(0.0, step_uv.y));
		vec4 mean = 2.0 * vec4(pixel.rgb, 1.0)
			+ vec4(left.rgb * left.a, left.a) + vec4(right.rgb * right.a, right.a)
			+ vec4(up.rgb * up.a, up.a) + vec4(down.rgb * down.a, down.a);
		pixel.rgb = mix(pixel.rgb, mean.rgb / mean.a, neighbor_softness);
	}
	if (reveal_radius > 0.0 && camera_pass > 0.5 && -VERTEX.z < reveal_center.z - 0.14) {
		float radial = distance(SCREEN_UV * VIEWPORT_SIZE, reveal_center.xy) / reveal_radius;
		float coverage = mix(0.18, 1.0, smoothstep(0.34, 1.0, radial));
		if (canopy) {
			// Leave the feet and a short stretch of path clear even under overlapping branches.
			coverage = smoothstep(0.52, 1.32, radial);
		}
		vec2 pixel_position = floor(SCREEN_UV * VIEWPORT_SIZE);
		float threshold = fract(52.9829189 * fract(dot(pixel_position, vec2(0.06711056, 0.00583715))));
		if (threshold > coverage) {
			discard;
		}
	}
	float facing_up = abs(dot(normalize(NORMAL), VIEW_MATRIX[1].xyz));
	float side = 1.0 - smoothstep(0.15, 0.86, facing_up);
	vec3 tint = ground_surface ? vec3(1.0) : mix(vec3(0.89, 0.90, 0.92), vec3(1.04, 1.02, 1.0), height_fraction);
	if (outdoor_relief && !atlas_floor) {
		tint *= mix(vec3(1.025, 1.018, 1.0), vec3(0.78, 0.81, 0.85), side);
	}
	if (subdue_plinth && local_height < -0.009) {
		tint *= vec3(0.33, 0.34, 0.39);
	}
	vec3 vertex_color = COLOR.rgb;
	if (ground_surface && !OUTPUT_IS_SRGB) {
		vertex_color = mix(vertex_color / 12.92, pow((vertex_color + 0.055) / 1.055, vec3(2.4)),
			step(vec3(0.04045), vertex_color));
	}
	ALBEDO = pixel.rgb * vertex_color * tint;
	vec3 world_point = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	ALBEDO *= sky_transmission(world_point, sky_projection, TIME);
	vec4 orm = vec4(1.0, ground_surface ? 0.92 : 1.0, 0.0, 0.0);
	vec3 tangent_normal = vec3(0.0, 0.0, 1.0);
	if (pbr_enabled) {
		orm = texture(pbr_orm, UV);
		tangent_normal = decode_pixel_normal(texture(pbr_normal, UV).rgb);
	}
	if (pixel_normals && orm.a < 0.5 && neighbor_softness == 0.0) {
		vec2 slope = atlas_relief(tiles, UV, pixel.rgb, ground_surface || facing_up > 0.86);
		tangent_normal.xy -= slope * mix(0.23, 0.37, side);
	}
	NORMAL = normalize(TANGENT * tangent_normal.x + BINORMAL * tangent_normal.y + NORMAL * tangent_normal.z);
	// Honor per-pixel PBR. Supplement uncategorized ice with a face-dependent
	// response and favor satin only on elevated, warm wooden surfaces.
	float roughness = orm.g;
	if (cave_material == 2) {
		float ice = smoothstep(0.035, 0.18, pixel.b - pixel.r) * side;
		roughness = min(roughness, mix(1.0, 0.38, ice));
	} else if (cave_material == 1) {
		float damp = smoothstep(0.11, 0.31, pixel.g) * side;
		roughness = min(roughness, mix(1.0, 0.68, damp));
	} else if (!outdoor_relief && !ground_surface) {
		float wood = smoothstep(0.035, 0.18, pixel.r - pixel.b) * (1.0 - side)
			* smoothstep(0.33, 0.83, local_height);
		roughness = min(roughness, mix(1.0, 0.60, wood));
	}
	float polished = 1.0 - smoothstep(0.32, 0.80, roughness);
	ROUGHNESS = clamp(roughness - 0.09 * polished, 0.23, 1.0);
	SPECULAR = mix(ground_surface ? 0.15 : 0.0, 0.45, polished);
	AO = mix(1.0, orm.r, 0.73);
	if (atlas_floor) {
		// Match the original StandardMaterial3D ground response.
		ROUGHNESS = orm.g;
		SPECULAR = 0.19;
		AO = orm.r;
	}
	if (contact_enabled) {
		AO *= contact_ambient(contact_field, world_point, contact_origin, contact_inverse_size);
	}
	AO_LIGHT_AFFECT = 0.0;
	if (shallow_motion > 0.0 && texture(shallow_slots, UV).r > 0.5) {
		vec2 p = floor((INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xz * 32.0) / 32.0;
		float t = floor(TIME * 12.0) / 12.0;
		float drift = sin(p.x * 1.2 + p.y * 2.5 - t * 0.32);
		float stream = sin(p.x * 4.8 - t * 1.1 + 1.5 * sin(p.y * 5.2 + t + drift));
		float cross_wave = sin(p.y * 10.5 + t * 0.68 + stream * 1.8 + drift);
		float caustic = 1.0 - smoothstep(0.04, 0.25, abs(stream - cross_wave * 0.65));
		float flash = smoothstep(0.91, 0.99, sin(p.y * 28.0 + t * 1.5 + stream)) * max(0.0, cross_wave);
		ALBEDO += shallow_motion * vec3(0.26, 0.70, 0.78) * (0.085 * caustic + 0.26 * flash);
	}
	ALBEDO *= scene_transmission(world_point, 1.0);
}
