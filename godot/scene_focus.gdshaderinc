global uniform vec4 focus_origin;
global uniform vec2 focus_axis;
global uniform vec3 focus_absorption;
global uniform sampler2D focus_passages : filter_linear, repeat_disable;

// Distances on the map plane in units of the camera's half-height at
// the player. Keep a long clear stretch of road behind the character.
vec3 scene_transmission(vec3 point, float response) {
	if (focus_origin.w <= 0.0) {
		return vec3(1.0);
	}
	vec3 offset = point - focus_origin.xyz;
	float depth = dot(offset.xz, focus_axis);
	float lateral = abs(dot(offset.xz, vec2(focus_axis.y, -focus_axis.x)));
	float side = smoothstep(0.52, 1.91, lateral);
	float far_shade = smoothstep(0.57, 2.40, -depth);
	float near_shade = smoothstep(0.46, 1.58, depth);
	// Branches and eaves between the camera and the player intercept more
	// light than the paving beneath them, even at the same projected pixel.
	float raised = smoothstep(0.15, 2.50, offset.y);
	float foreground = smoothstep(0.06, 1.02, depth) * raised;
	float shade = side + far_shade + 1.10 * near_shade;
	shade += 1.32 * foreground - (0.64 * side + 0.48 * foreground) * (far_shade + near_shade);
	vec2 uv = (point.xz + vec2(2.0)) / vec2(textureSize(focus_passages, 0));
	float opening = textureLod(focus_passages, uv, 0.0).r;
	float loss = focus_origin.w * shade * response * (1.0 - 0.68 * opening);
	return exp2(-focus_absorption * loss);
}
