shader_type canvas_item;
render_mode unshaded;

varying vec3 tint;

void vertex() {
	tint = COLOR.rgb;
}

void fragment() {
	float light = dot(COLOR.rgb, vec3(0.299, 0.587, 0.114));
	COLOR.rgb = tint * (0.4 + light * 0.6);
}
