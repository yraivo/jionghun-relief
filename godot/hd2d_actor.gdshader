shader_type spatial;
render_mode cull_disabled, depth_draw_opaque, specular_disabled;

#include "res://pixel_relief.gdshaderinc"

uniform sampler2D sprite_sheet : source_color, filter_nearest, repeat_disable;
uniform vec2 frame_grid = vec2(4.0);
uniform bool face_camera = true;
varying vec3 relief_right;
varying vec3 relief_up;
varying vec2 outline;
varying vec2 body_curve;

void vertex() {
	if (face_camera) {
		vec2 heading = MAIN_CAM_INV_VIEW_MATRIX[2].xz;
		vec3 facing = dot(heading, heading) > 0.0001 ? normalize(vec3(heading.x, 0.0, heading.y)) : vec3(0.0, 0.0, 1.0);
		vec3 right = cross(vec3(0.0, 1.0, 0.0), facing);
		MODELVIEW_MATRIX = VIEW_MATRIX * mat4(vec4(right, 0.0), vec4(0.0, 1.0, 0.0, 0.0),
			vec4(facing, 0.0), MODEL_MATRIX[3]);
		MODELVIEW_NORMAL_MATRIX = mat3(MODELVIEW_MATRIX);
	}
	relief_right = normalize(MODELVIEW_MATRIX[0].xyz);
	relief_up = normalize(MODELVIEW_MATRIX[1].xyz);
}

void fragment() {
	vec4 pixel = texture(sprite_sheet, UV);
	outline = pixel_outline(sprite_sheet, UV, frame_grid);
	vec2 frame = fract(UV * frame_grid) - vec2(0.5, 0.56);
	body_curve = frame * vec2(1.9, -0.75);
	vec2 slope = pixel_relief(sprite_sheet, UV, frame_grid, pixel.rgb, true);
	NORMAL = normalize(NORMAL - relief_right * slope.x * 0.50 + relief_up * slope.y * 0.50);
	ALBEDO = pixel.rgb * COLOR.rgb;
	ALPHA = pixel.a * COLOR.a;
	ALPHA_SCISSOR_THRESHOLD = 0.45;
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
	float foot = smoothstep(0.79, 0.97, fract(UV.y * frame_grid.y));
	AO = 1.0 - foot * 0.12;
}

void light() {
	vec2 plane_light = vec2(dot(relief_right, LIGHT), dot(relief_up, LIGHT));
	float facing = dot(NORMAL, LIGHT);
	float side_fill = dot(body_curve, plane_light);
	float diffuse = max(facing * 0.65 + side_fill + 0.085, 0.0);
	float rim = max(dot(outline, plane_light), 0.0);
	float rim_strength = LIGHT_IS_DIRECTIONAL ? 0.20 : 0.44;
	DIFFUSE_LIGHT += (diffuse + rim * rim_strength) * ATTENUATION * LIGHT_COLOR / PI;
}
