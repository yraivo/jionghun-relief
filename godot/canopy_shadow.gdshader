shader_type spatial;
render_mode cull_disabled, unshaded;

// Shadow-only geometry. Use the original animated cutout without requesting
// another generated StandardMaterial3D variant on the first forest transfer.
uniform sampler2D canopy : filter_linear_mipmap, repeat_enable;
uniform vec2 repeats;

void fragment() {
	ALPHA = texture(canopy, UV * repeats).a;
	ALPHA_SCISSOR_THRESHOLD = 0.52;
}
