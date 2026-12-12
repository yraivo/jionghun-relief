shader_type canvas_item;
render_mode unshaded;

uniform sampler2D incoming : filter_linear, repeat_disable;
uniform sampler2D mask : filter_nearest, repeat_disable;
uniform float display_scale = 1.0;
uniform vec4 source_rect = vec4(0.0, 0.0, 1.0, 1.0);
uniform bool menu_backdrop = false;
uniform bool transition_running = false;
uniform bool masked = false;
uniform float progress = 0.0;
uniform float vague = 0.15625;

vec2 sharp_uv(vec2 uv, vec2 resolution) {
	vec2 texel = uv * resolution;
	float scale = max(display_scale, 1.0);
	float plateau = 0.5 - 0.5 / scale;
	vec2 center = fract(texel) - 0.5;
	vec2 offset = (center - clamp(center, vec2(-plateau), vec2(plateau))) * scale;
	return (floor(texel) + 0.5 + offset) / resolution;
}

void fragment() {
	vec2 resolution = 1.0 / TEXTURE_PIXEL_SIZE;
	vec2 uv = sharp_uv(source_rect.xy + UV * source_rect.zw, resolution);
	vec3 old_pixel = texture(TEXTURE, uv).rgb;
	float old_weight = 1.0 - progress;
	if (masked) {
		old_weight = clamp((texture(mask, UV).r - progress) / vague, 0.0, 1.0);
	}
	vec3 pixel = transition_running ? mix(texture(incoming, uv).rgb, old_pixel, old_weight) : old_pixel;
	float alpha = 1.0;
	if (menu_backdrop) {
		float value = max(pixel.r, max(pixel.g, pixel.b));
		float content = smoothstep(0.13, 0.64, value);
		alpha = mix(0.16, 0.99, content);
		pixel = mix(vec3(0.16, 0.105, 0.070), pixel, max(0.2, content));
		vec2 half_size = resolution * display_scale * 0.5;
		vec2 corner = abs((UV * 2.0 - 1.0) * half_size) - half_size + 13.0;
		float edge = length(max(corner, vec2(0.0))) + min(max(corner.x, corner.y), 0.0) - 13.0;
		float trim = smoothstep(-3.0, -0.7, edge);
		pixel = mix(pixel, vec3(0.63, 0.49, 0.33), trim * 0.62);
		alpha = max(alpha, trim * 0.65) * (1.0 - smoothstep(-0.9, 0.3, edge));
	}
	COLOR = vec4(pixel, alpha);
}
