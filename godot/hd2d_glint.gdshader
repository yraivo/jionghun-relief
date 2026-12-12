shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled;

instance uniform float phase;
instance uniform float hint_kind;
uniform vec2 player_xz = vec2(-10000.0);
varying float proximity;

void vertex() {
	MODELVIEW_MATRIX = VIEW_MATRIX * mat4(MAIN_CAM_INV_VIEW_MATRIX[0],
		MAIN_CAM_INV_VIEW_MATRIX[1], MAIN_CAM_INV_VIEW_MATRIX[2], MODEL_MATRIX[3]);
	proximity = 1.0 - smoothstep(0.65, 4.0, length(MODEL_MATRIX[3].xz - player_xz));
}

float spark(vec2 p) {
	vec2 axis = abs(p);
	float core = exp(-dot(p, p) * 8.0);
	float rays = max(exp(-axis.x * 11.0 - axis.y * 2.0), exp(-axis.y * 11.0 - axis.x * 2.0));
	return (0.6 * core + rays) * (1.0 - smoothstep(0.7, 1.4, length(p)));
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	p.y = -p.y;
	float t = TIME * 1.55 + phase;
	float pulse = 0.5 + 0.5 * sin(t);
	vec2 core = p - vec2(0.0, -0.16);
	float radius = length(core);
	float haze = 0.20 * exp(-20.0 * radius * radius) + 0.07 * exp(-5.0 * radius * radius);
	float stars = spark(core / mix(0.18, 0.26, pulse));
	for (int i = 0; i < 4; i++) {
		float age = fract(TIME * 0.24 + phase + float(i) * 0.25);
		float angle = age * TAU + phase + float(i) * 2.4;
		vec2 orbit = vec2(cos(angle) * (0.11 + 0.21 * age), -0.32 + age * 1.04 + 0.055 * sin(angle));
		stars += spark((p - orbit) / mix(0.12, 0.18, pulse)) * sin(age * PI);
	}
	float ring = 0.0;
	vec3 tint = vec3(1.0, 0.53, 0.12);
	if (hint_kind > 1.5) {
		tint = vec3(0.29, 1.0, 0.62);
		float ellipse = length((core + vec2(0.0, 0.08)) * vec2(1.0, 1.8));
		ring = 0.42 * exp(-55.0 * abs(ellipse - mix(0.24, 0.33, pulse)));
	} else if (hint_kind > 0.5) {
		tint = vec3(0.32, 0.86, 1.0);
	}
	vec3 hot = hint_kind > 1.5 ? vec3(1.0, 0.88, 0.53) : vec3(1.0, 0.97, 0.83);
	ALBEDO = mix(tint, hot, clamp(stars * 0.62 + ring, 0.0, 1.0));
	EMISSION = ALBEDO * (0.95 + 1.3 * proximity);
	ALPHA = clamp((stars + ring + haze) * mix(0.56, 0.84, pulse) * mix(0.78, 1.5, proximity), 0.0, 1.0);
}
