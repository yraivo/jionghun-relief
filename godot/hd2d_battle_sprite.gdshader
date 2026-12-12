shader_type canvas_item;
render_mode unshaded, blend_mix;

uniform float hue_shift;
uniform vec4 tone;
uniform vec4 flash;
uniform float dissolve;

varying vec4 modulation;

void vertex() {
	modulation = COLOR;
}

void fragment() {
	vec4 pixel = texture(TEXTURE, UV);
	vec3 rgb = pixel.rgb;
	if (hue_shift != 0.0) {
		vec4 c = rgb.g < rgb.b ? vec4(rgb.bg, -1.0, 2.0 / 3.0) : vec4(rgb.gb, 0.0, -1.0 / 3.0);
		vec4 q = rgb.r < c.x ? vec4(c.xyw, rgb.r) : vec4(rgb.r, c.yzx);
		float chroma = q.x - min(q.w, q.y);
		float hue = abs(q.z + (q.w - q.y) / (6.0 * chroma + 1e-10));
		vec3 ramp = clamp(abs(fract(hue + hue_shift + vec3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0) - 1.0, 0.0, 1.0);
		rgb = vec3(q.x - chroma) + chroma * ramp;
	}
	float gray = dot(rgb, vec3(0.299, 0.587, 0.114));
	rgb = clamp(mix(rgb, vec3(gray), tone.a) + tone.rgb, vec3(0.0), vec3(1.0));
	float grain = fract(sin(dot(floor(UV / TEXTURE_PIXEL_SIZE), vec2(12.9898, 78.233))) * 43758.5453);
	float alpha = pixel.a * (1.0 - step(grain, dissolve) * step(0.001, dissolve));
	COLOR = vec4(mix(rgb, flash.rgb, flash.a), alpha) * modulation;
}
