shader_type canvas_item;
render_mode unshaded, blend_mix;

uniform vec4 tone = vec4(0.0);

varying vec4 modulation;

void vertex() {
	modulation = COLOR;
}

void fragment() {
	vec4 pixel = texture(TEXTURE, UV);
	float gray = dot(pixel.rgb, vec3(0.299, 0.587, 0.114));
	vec3 rgb = clamp(mix(pixel.rgb, vec3(gray), tone.a) + tone.rgb, vec3(0.0), vec3(1.0));
	COLOR = vec4(rgb, pixel.a) * modulation;
}
