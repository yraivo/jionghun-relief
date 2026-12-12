shader_type spatial;
render_mode unshaded, cull_disabled, blend_add, depth_draw_never, fog_disabled;

uniform vec4 tint : source_color = vec4(1.0, 0.84, 0.64, 1.0);
uniform float energy = 0.0;

void fragment() {
	float side = 1.0 - smoothstep(0.15, 0.5, abs(UV.x - 0.5));
	float length_fade = smoothstep(0.0, 0.08, UV.y) * (1.0 - smoothstep(0.12, 1.0, UV.y));
	float mullion = mix(0.42, 1.0, smoothstep(0.038, 0.13, abs(UV.x - 0.5)));
	ALBEDO = tint.rgb;
	ALPHA = min(0.064, energy * 0.021) * side * length_fade * mullion;
}
