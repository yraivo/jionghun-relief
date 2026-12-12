shader_type spatial;
render_mode unshaded, cull_disabled, blend_add, depth_draw_never;

uniform sampler2D pane : source_color, filter_nearest, repeat_disable;
uniform vec4 tint : source_color = vec4(1.0, 0.735, 0.485, 1.0);
uniform float energy = 0.0;
uniform int fixture_mask = 0;
uniform vec4 pane_bounds = vec4(0.0, 0.0, 1.0, 1.0);

void fragment() {
	vec4 original = texture(pane, UV);
	float value = max(original.r, max(original.g, original.b));
	float chroma = value - min(original.r, min(original.g, original.b));
	float stained = smoothstep(0.09, 0.30, chroma);
	vec2 pane_uv = (UV - pane_bounds.xy) / (pane_bounds.zw - pane_bounds.xy);
	float inside = step(0.0, min(pane_uv.x, pane_uv.y)) * step(max(pane_uv.x, pane_uv.y), 1.0);
	vec2 border = min(pane_uv, 1.0 - pane_uv);
	float core = smoothstep(0.0, 0.15, min(border.x, border.y));
	float mask;
	if (fixture_mask == 2 || fixture_mask == 3) {
		mask = smoothstep(0.40, 0.80, min(original.r, original.g));
		if (fixture_mask == 2) {
			mask *= (1.0 - smoothstep(0.29, 0.67, original.b)) * (1.0 - smoothstep(0.42, 0.76, UV.y));
		}
		ALBEDO = tint.rgb * (1.80 + 0.78 * mask) * energy;
	} else {
		if (fixture_mask == 1) {
			mask = smoothstep(0.40, 0.79, min(original.g, original.b))
				* (1.0 - smoothstep(0.11, 0.37, original.b - original.r));
		} else if (fixture_mask == 4) {
			// The gold frame is redder than the glazed pixels inside it.
			mask = smoothstep(0.025, 0.068, max(original.g, original.b))
				* (1.0 - smoothstep(0.008, 0.063, original.r - original.b));
		} else {
			float dark_glass = (1.0 - smoothstep(0.13, 0.37, value)) * smoothstep(0.017, 0.055, value);
			mask = core * max(dark_glass, stained * 0.35);
		}
		vec3 amber_edge = tint.rgb * vec3(1.17, 0.57, 0.36);
		ALBEDO = mix(amber_edge, tint.rgb, core) * (0.93 + 0.39 * core) * energy;
	}
	ALPHA = original.a * inside * mask;
}
