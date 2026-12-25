shader_type canvas_item;
render_mode unshaded;

uniform vec4 tone;
uniform bool targeting;

void fragment() {
	vec2 distance_from_center = (UV - vec2(0.55, 0.54)) * vec2(1.12, 0.84);
	float distance_squared = dot(distance_from_center, distance_from_center);
	float edge = smoothstep(0.10, 0.53, distance_squared);
	vec2 texel = TEXTURE_PIXEL_SIZE * (0.6 + 2.4 * edge);
	vec3 pixel = texture(TEXTURE, UV).rgb * 0.52;
	pixel += (texture(TEXTURE, UV + texel).rgb + texture(TEXTURE, UV - texel).rgb) * 0.24;
	float gray = dot(pixel, vec3(0.299, 0.587, 0.114));
	vec3 ambient = mix(vec3(0.73, 0.83, 0.89), vec3(1.06, 0.99, 0.86), exp(-7.5 * distance_squared));
	vec3 floor_light = vec3(0.05, 0.04, 0.025) * exp(-20.0 * pow(UV.y - 0.72, 2.0));
	vec3 rgb = clamp(mix(pixel, vec3(gray), tone.a) + tone.rgb, vec3(0.0), vec3(1.0));
	COLOR = vec4((rgb * ambient + floor_light) * (1.0 - 0.61 * edge) * (targeting ? 0.67 : 1.0), 1.0);
}
