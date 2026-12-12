shader_type spatial;
render_mode cull_disabled, depth_draw_opaque;

#include "res://pixel_relief.gdshaderinc"

uniform sampler2D tiles : source_color, filter_nearest, repeat_disable;
uniform float strength : hint_range(0.0, 1.0) = 1.0;
uniform bool contact_enabled = false;
uniform sampler2D contact_field : filter_linear, repeat_disable;
uniform vec3 contact_origin;
uniform vec2 contact_inverse_size;

void fragment() {
	vec4 painted = texture(tiles, UV);
	vec4 neutral = texture(tiles, UV2);
	vec3 luma = vec3(0.2126, 0.7152, 0.0722);
	float painted_ao = dot(painted.rgb, luma) / max(dot(neutral.rgb, luma), 0.02);
	ALBEDO = neutral.rgb;
	AO = mix(1.0, clamp(painted_ao, 0.32, 1.0), strength);
	if (contact_enabled) {
		vec3 world_point = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
		AO *= contact_ambient(contact_field, world_point, contact_origin, contact_inverse_size);
	}
	AO_LIGHT_AFFECT = 0.0;
	ROUGHNESS = 0.94;
	SPECULAR = 0.0;
}
