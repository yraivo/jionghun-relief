shader_type spatial;
render_mode cull_disabled, unshaded;

// Shadow-only geometry. Use the original animated cutout without requesting
// another generated StandardMaterial3D variant on the first forest transfer.
uniform sampler2D canopy : filter_linear_mipmap, repeat_enable;
uniform vec2 repeats;
uniform float sky_motion = 0.0;

void fragment() {
	vec2 point = UV * repeats;
	float gust = TIME * 1.36 + point.x * 3.7 + point.y * 5.2;
	vec2 flutter = vec2(sin(gust + sin(19.0 * point.y)), cos(0.83 * gust + 13.0 * point.x));
	point += flutter * sky_motion * 0.014;
	float cover = texture(canopy, point).a;
	float gaps = sin(87.0 * point.x + 1.8 * sin(44.0 * point.y + point.x * 24.0))
		* cos(97.0 * point.y + 1.6 * sin(49.0 * point.x - point.y * 41.0));
	ALPHA = cover - sky_motion * max(0.0, gaps) * 0.82;
	ALPHA_SCISSOR_THRESHOLD = 0.52;
}
