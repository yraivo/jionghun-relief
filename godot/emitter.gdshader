shader_type spatial;
render_mode cull_disabled, unshaded, blend_add, depth_draw_never;

uniform vec4 tint : source_color = vec4(1.0, 0.51, 0.22, 1.0);
uniform float energy = 1.0;
uniform bool flame = false;

void fragment() {
	vec2 pixel = floor(UV * 18.0) / 18.0;
	float core = 1.0 - smoothstep(0.08, 0.37, length(UV - 0.5));
	float brightness = 1.1 + 2.0 * core;
	vec3 color = tint.rgb;
	float coverage = 1.0 - smoothstep(0.22, 0.49, length(UV - 0.5));
	if (flame) {
		float rise = 1.0 - pixel.y;
		float drift = sin(TIME * 6.0 + rise * 12.0) * 0.11 * rise;
		float width = 0.43 - 0.35 * rise;
		float taper = abs(pixel.x - 0.5 + drift) / width;
		float licks = sin(pixel.x * 36.0 + TIME * 5.0) * 0.17;
		if (rise + licks > 0.88 || taper > 0.9) {
			discard;
		}
		color = mix(tint.rgb, vec3(1.0, 0.71, 0.29), (1.0 - taper) * (1.0 - rise));
		brightness = 1.2 + (1.0 - taper) * (1.0 - rise) * 2.7;
		coverage = 1.0 - smoothstep(0.61, 0.94, taper);
	}
	ALBEDO = color * brightness * energy;
	ALPHA = coverage;
}
