shader_type canvas_item;
render_mode unshaded;

uniform sampler2D backdrop : hint_screen_texture, filter_linear_mipmap, repeat_disable;

void fragment() {
	vec3 scene = textureLod(backdrop, SCREEN_UV, 1.95).rgb;
	float vignette = dot(SCREEN_UV - 0.5, SCREEN_UV - 0.5);
	COLOR = vec4(scene * (0.65 - vignette * 0.27) + vec3(0.058, 0.033, 0.017), 1.0);
}
