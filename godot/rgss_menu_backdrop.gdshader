shader_type canvas_item;
render_mode unshaded;

uniform sampler2D backdrop : hint_screen_texture, filter_linear_mipmap, repeat_disable;
uniform float panel_right = 720.0;
uniform bool party = true;

void fragment() {
	vec2 viewport = 1.0 / SCREEN_PIXEL_SIZE;
	float scale = min(viewport.x / 1280.0, viewport.y / 720.0);
	float x = (SCREEN_UV.x - 0.5) * viewport.x / scale + 640.0;
	bool panel = x < panel_right;
	float dim = panel || (party && x >= 960.0) ? 0.62 : 0.10;
	vec3 scene = textureLod(backdrop, SCREEN_UV, panel ? max(0.0, 1.28 + log2(scale)) : 0.0).rgb;
	if (panel) {
		float gray = dot(scene, vec3(0.2126, 0.7152, 0.0722));
		scene = mix(vec3(gray), scene, 0.45) * vec3(0.94, 0.98, 1.06);
	}
	COLOR = vec4(mix(scene, vec3(0.020, 0.024, 0.039), dim), 1.0);
}
