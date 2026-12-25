shader_type spatial;
render_mode blend_add, unshaded, depth_draw_never, fog_disabled, shadows_disabled;

// Project only onto the actual visible surface inside this small volume.
// No Light3D, shadow map, full-screen pass or texture painted over the door.
uniform sampler2D scene_depth : hint_depth_texture, repeat_disable, filter_nearest;
uniform vec3 radiance;
uniform float half_width;
uniform float reach;
uniform float lift;
uniform float softness;
uniform bool cave;
uniform bool door;
uniform bool steps;

void fragment() {
	float depth = textureLod(scene_depth, SCREEN_UV, 0.0).r;
	vec4 view = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, depth, 1.0);
	vec3 surface = (INV_VIEW_MATRIX * vec4(view.xyz / view.w, 1.0)).xyz;
	vec3 p = transpose(mat3(MODEL_MATRIX)) * (surface - MODEL_MATRIX[3].xyz);
	p += vec3(0.0, lift, reach * 0.5);
	float z = max(0.0, p.z);
	float u = z / reach;
	float edge = abs(p.x - 0.07 * z) - half_width;
	float penumbra = softness + 0.29 * z;
	float spread = 1.0 - smoothstep(-0.65 * penumbra, penumbra, edge - z * 0.13);
	float floor_mask = 1.0 - smoothstep(0.06, steps ? 0.94 : 0.38, abs(p.y));
	vec3 normal = cross(dFdx(p), dFdy(p));
	floor_mask *= mix(steps ? 0.6 : 0.08, 1.0, abs(normal.y) / max(length(normal), 0.000001));
	float pool = spread * floor_mask * smoothstep(-0.3, 0.18, p.z)
		* (1.0 - smoothstep(0.0, 1.0, u));
	float spill = pool * 0.82;
	if (door) {
		float seam = (1.0 - smoothstep(-0.06, 0.1, edge)) * floor_mask
			* (1.0 - smoothstep(0.01, 0.21, abs(p.z - 0.18)));
		float jamb = (1.0 - smoothstep(0.0, 0.14, abs(edge)))
			* (1.0 - smoothstep(0.1, 0.54, abs(p.z)))
			* (1.0 - smoothstep(0.0, 1.46, abs(p.y)));
		float sill = (1.0 - smoothstep(0.02, 0.16, abs(p.y)))
			* (1.0 - smoothstep(0.12, 0.36, abs(p.z)))
			* (1.0 - smoothstep(-0.12, 0.04, edge));
		spill += 0.68 * seam + 0.45 * jamb + 1.4 * sill;
	} else if (cave) {
		// Keep the glow low and soft across the rock.
		spill += 0.42 * (1.0 - smoothstep(0.02, 0.53, abs(p.y)))
			* (1.0 - smoothstep(0.1, 0.72, abs(p.z))) * spread;
	}
	ALBEDO = radiance * spill;
	ALPHA = 1.0;
}
