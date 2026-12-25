shader_type spatial;
render_mode cull_disabled, depth_draw_always;

#include "res://pixel_relief.gdshaderinc"
#include "res://scene_focus.gdshaderinc"

uniform sampler2D tiles : source_color, filter_nearest, repeat_disable;
uniform sampler2D scene_color : hint_screen_texture, filter_linear_mipmap, repeat_disable;
uniform sampler2D scene_depth : hint_depth_texture, filter_nearest, repeat_disable;
uniform vec4 reflection_tint : source_color = vec4(0.51, 0.68, 0.68, 1.0);
uniform int phase_width = 0;
uniform int phase = 0;
uniform float ripple = 0.039;
uniform float pixel_light = 0.0;
uniform vec3 sky_projection = vec3(0.0);
uniform float water_motion = 0.0;
uniform float open_water : hint_range(0.0, 1.0) = 0.0;
uniform int painted_pool = 0;
uniform vec2 map_size = vec2(0.0);
uniform vec2 fog_range;
uniform vec4 sky_horizon : source_color;
uniform vec4 sky_below : source_color;
varying vec3 world_position;
varying vec2 map_point;
varying float water_coverage;
varying float wave_crest;
varying float water_contact;

void vertex() {
	if (painted_pool > 0) {
		VERTEX.y += 0.009;
	}
	world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	map_point = VERTEX.xz;
}

float water_mask(vec3 color) {
	if (painted_pool == 1) {
		return smoothstep(0.012, 0.045, color.b - color.r) * smoothstep(0.014, 0.065, color.g - color.b);
	}
	if (painted_pool == 2) {
		return smoothstep(0.032, 0.11, color.g - color.b) * smoothstep(0.06, 0.23, color.g - color.r);
	}
	return smoothstep(-0.035, 0.037, color.b - color.r);
}

vec2 water_texel(vec2 uv) {
	return uv * vec2(textureSize(tiles, 0)) + vec2(float(phase * phase_width), 0.0);
}

float water_rim_sample(vec2 texel, ivec2 low, ivec2 high) {
	return water_mask(texelFetch(tiles, clamp(ivec2(floor(texel)), low, high), 0).rgb);
}

float obstacle_at(vec2 uv, vec3 view_point, vec3 up, mat4 inverse_projection) {
	if (any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0)))) {
		return 0.0;
	}
	float depth = texture(scene_depth, uv).r;
	if (depth <= 0.0) {
		return 0.0;
	}
	#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	vec3 ndc = vec3(uv, depth) * 2.0 - 1.0;
	#else
	vec3 ndc = vec3(uv * 2.0 - 1.0, depth);
	#endif
	vec4 sample_point = inverse_projection * vec4(ndc, 1.0);
	vec3 delta = sample_point.xyz / sample_point.w - view_point;
	float height = dot(delta, up);
	float distance_xz = length(delta - up * height);
	// Ignore coplanar ground under the water and geometry high above the waterline.
	return smoothstep(0.032, 0.13, height) * (1.0 - smoothstep(0.43, 0.92, height))
		* (1.0 - smoothstep(0.14, 0.61, distance_xz));
}

// Short reflected rays only. Reject the painted floor, foreground occluders
// and samples beyond the viewport instead of stretching their colors.
vec4 bank_reflection(vec3 origin, vec3 ray, vec3 up, mat4 projection, mat4 inverse_projection) {
	for (int i = 1; i <= 10; i++) {
		float t = float(i) * (0.12 + 0.036 * float(i));
		vec3 probe = origin + t * ray;
		vec4 clip = projection * vec4(probe, 1.0);
		vec2 uv = clip.xy / clip.w * 0.5 + 0.5;
		vec2 border = min(uv, vec2(1.0) - uv);
		if (min(border.x, border.y) <= 0.0) {
			break;
		}
		float depth = textureLod(scene_depth, uv, 0.0).r;
		#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
		depth = depth * 2.0 - 1.0;
		#endif
		vec4 hit = inverse_projection * vec4(uv * 2.0 - 1.0, depth, 1.0);
		vec3 point = hit.xyz / hit.w;
		float error = point.z - probe.z;
		if (error >= 0.0) {
			float height = dot(point - origin, up);
			float weight = smoothstep(0.015, 0.20, height) * (1.0 - smoothstep(1.8, 5.0, t));
			weight *= (1.0 - smoothstep(0.28, 0.66, error)) * smoothstep(0.0, 0.04, min(border.x, border.y));
			return vec4(textureLod(scene_color, uv, 0.6).rgb, weight);
		}
	}
	return vec4(0.0);
}

void fragment() {
	vec2 texel = water_texel(UV);
	LIGHT_VERTEX = VERTEX + pixel_light * texel_light_offset(VERTEX, texel);
	ivec2 pixel_at = ivec2(floor(texel));
	ivec2 low = tile_atlas_inner(pixel_at);
	ivec2 high = low + ivec2(TILE_ATLAS_CELL - 1);
	vec4 pixel = texelFetch(tiles, pixel_at, 0);
	if (pixel.a < 0.5) {
		discard;
	}
	// Match the RM pixel grid in world space so highlights stay on the river as the camera moves.
	vec3 world_normal = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
	bool cascade = abs(world_normal.y) < 0.65;
	vec2 flow_point = cascade ? vec2(world_position.x + world_position.z, -world_position.y) : world_position.xz;
	vec2 p = (floor(flow_point * 32.0) + 0.5) / 32.0;
	if (cascade) {
		p.y -= TIME * 0.70;
	}
	float ocean = cascade ? 1.0 : open_water;
	float drift = sin(dot(p, vec2(1.83, 0.65)) + TIME * 0.21);
	float drift_time = cascade ? 0.0 : TIME;
	float wave_a = dot(p, vec2(1.28, 3.0)) - drift_time * 0.78 + 0.65 * drift;
	float wave_b = dot(p, vec2(-7.2, 11.6)) + drift_time * 1.15
		+ 1.60 * sin(dot(p, vec2(0.72, 1.24)) + drift);
	vec2 waves = vec2(cos(wave_a), sin(wave_b));
	float detail = 1.0 - smoothstep(0.045, 0.15, max(fwidth(flow_point.x), fwidth(flow_point.y)));
	vec2 slope = waves.x * vec2(0.32, 0.76) + waves.y * vec2(-0.38, 0.30) * detail;
	float water = water_mask(pixel.rgb);
	if (painted_pool > 0 && water < 0.15) {
		discard;
	}
	vec2 edge_distance = min(map_point, map_size - map_point);
	float edge_near = min(edge_distance.x, edge_distance.y);
	float edge_fade = (map_size.x > 0.0 && !cascade) ? 1.0 - smoothstep(-6.0, 3.0, edge_near) : 0.0;
	// RGBA encodes open water neighbours (+x, +z, -x, -z). Use the tile's
	// own local coordinates so rounding at a shared vertex cannot flip sides.
	vec4 connected = step(vec4(0.5), COLOR);
	vec2 cell = clamp((texel - vec2(low)) / float(TILE_ATLAS_CELL), vec2(0.0), vec2(1.0));
	vec4 cell_edges = vec4(1.0 - cell.x, 1.0 - cell.y, cell.x, cell.y);
	vec4 edges = cell_edges + connected;
	float bank = min(min(edges.x, edges.y), min(edges.z, edges.w));
	if (painted_pool > 0) {
		bank = 1.0;
	}
	float shore = 1.0 - smoothstep(0.026, 0.64, bank);
	float obstacle = 0.0;
	float footprint = max(length(dFdx(world_position)), length(dFdy(world_position)));
	if (!cascade && water > 0.15) {
		vec2 reach = vec2(clamp(0.25 / max(footprint, 0.001), 2.0, 15.0)) / VIEWPORT_SIZE;
		vec3 up = VIEW_MATRIX[1].xyz;
		for (int i = 0; i < 4; i++) {
			vec2 offset = i < 2 ? vec2(reach.x, 0.0) : vec2(0.0, reach.y);
			offset *= (i % 2 == 0) ? 1.0 : -1.0;
			obstacle = max(obstacle, obstacle_at(SCREEN_UV + offset, VERTEX, up, INV_PROJECTION_MATRIX));
		}
	}
	// Rounded banks inside shoreline autotiles still get a painted rim.
	// Do not manufacture a shoreline from the color of an isolated atlas cell.
	float rim = 0.0;
	if (cascade || painted_pool > 0 || any(lessThan(connected, vec4(1.0)))) {
		float reach = 1.35 + 0.38 * ocean * sin(wave_a * 0.3 + TIME);
		vec2 dx = vec2(reach, 0.0), dz = vec2(0.0, reach);
		rim = 1.0 - min(min(water_rim_sample(texel + dx, low, high), water_rim_sample(texel - dx, low, high)),
			min(water_rim_sample(texel + dz, low, high), water_rim_sample(texel - dz, low, high)));
		if (!cascade && painted_pool == 0) {
			vec4 shared_edge_distance = cell_edges + (1.0 - connected);
			rim *= smoothstep(0.016, 0.078, min(min(shared_edge_distance.x, shared_edge_distance.y),
				min(shared_edge_distance.z, shared_edge_distance.w)));
		}
	}
	float contact = cascade ? 0.0 : max(max(shore, rim * 0.68), obstacle);
	float open = 1.0 - contact * 0.94;
	vec3 bump = cascade ? TANGENT * slope.x + BINORMAL * slope.y : (VIEW_MATRIX * vec4(slope.x, 0.0, slope.y, 0.0)).xyz;
	NORMAL = normalize(NORMAL + bump * ripple * water * mix(0.85, 1.55, ocean) * open * (1.0 - 0.74 * edge_fade));
	float crest = smoothstep(0.37, 0.97, 0.52 * waves.x + 0.48 * waves.y);
	crest *= smoothstep(-0.64, 0.62, drift) * detail * mix(0.43, 1.0, ocean) * open;
	float grazing = pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 2.0);
	vec3 bed = textureLod(scene_color, clamp(SCREEN_UV + slope * ripple * 0.027, vec2(0.0), vec2(1.0)), 0.8).rgb;
	vec3 deep = mix(vec3(0.025, 0.090, 0.132), vec3(0.024, 0.109, 0.154), ocean);
	vec3 tint = mix(deep, vec3(0.020, 0.049, 0.064), contact * 0.74);
	float tint_weight = painted_pool > 0 ? 0.68 : mix(mix(0.52, 0.74, ocean), 0.92, edge_fade);
	vec3 surface = mix(pixel.rgb, tint, tint_weight);
	surface *= (1.0 - contact * 0.23) * (1.0 + ocean * waves.x * 0.04 * open * (1.0 - edge_fade));
	surface = mix(surface, bed, 0.06 * (1.0 - grazing) * open);
	if (cascade) {
		surface = mix(surface, vec3(0.20, 0.37, 0.42), 0.28 * rim);
	}
	ALBEDO = mix(pixel.rgb, surface, water);
	EMISSION = water * reflection_tint.rgb * (0.13 * grazing * open + (cascade ? rim * 0.095 : 0.0));
	if (water_motion > 0.0 && water > 0.15 && !cascade) {
		float clock = floor(TIME * 12.0) / 12.0;
		float gust = sin(p.x * 1.62 - p.y * 0.85 + clock * 0.43 + drift);
		float swell = sin(p.y * 8.6 + p.x * 1.3 - clock * 1.4 + drift + gust);
		float chop = sin(p.x * 6.9 + p.y * 3.5 + clock * 1.8 + 1.7 * swell + waves.y);
		float comb = p.y * 24.0 + 1.4 * swell + 0.7 * chop - clock * 2.1;
		float glint = smoothstep(0.78, 0.97, cos(comb)) * smoothstep(0.44, 0.90, chop * 0.52 + swell * 0.37 + gust * 0.29);
		float wash = 0.10 + 0.039 * swell + 0.036 * chop;
		float foam = 1.0 - smoothstep(0.014, 0.042, abs(bank - wash));
		foam = max(foam, rim * 0.85) * smoothstep(-0.47, 0.55, chop + 0.28 * swell);
		float motion = water_motion * water * detail * (1.0 - edge_fade);
		float sparkle = glint * open * mix(0.21, 0.42, ocean) + foam * mix(0.13, 0.40, ocean);
		ALBEDO += vec3(0.76, 0.93, 1.0) * motion * sparkle;
		if (painted_pool == 0 && motion > 0.02) {
			vec3 up = VIEW_MATRIX[1].xyz;
			vec3 origin = VERTEX + (VIEW_MATRIX * vec4(p.x - world_position.x, 0.0, p.y - world_position.z, 0.0)).xyz;
			vec3 facet = normalize(up + VIEW_MATRIX[0].xyz * (chop * 0.027) + VIEW_MATRIX[2].xyz * (swell * 0.046));
			vec4 reflected = bank_reflection(origin, reflect(-VIEW, facet), up, PROJECTION_MATRIX, INV_PROJECTION_MATRIX);
			float mirror = reflected.a * motion * (0.30 + 0.35 * grazing) * (1.0 - 0.72 * foam);
			ALBEDO *= 1.0 - mirror;
			EMISSION += mirror * min(reflected.rgb, vec3(1.0)) * vec3(0.73, 0.91, 1.0);
		}
	}
	vec3 falloff = scene_transmission(world_position, 1.0);
	ALBEDO *= sky_transmission(world_position, sky_projection, TIME) * falloff;
	EMISSION *= falloff;
	water_coverage = water;
	wave_crest = crest * (1.0 - edge_fade);
	water_contact = contact;
	ROUGHNESS = mix(1.0, 0.39 + 0.21 * contact, water);
	SPECULAR = 0.0;
	// Water reads the opaque buffers, so the boundary pass cannot see its depth.
	// Fade the extension here in the same world-space interval as the land.
	FOG = vec4(0.0);
	if (map_size.x > 0.0) {
		float outside = length(min(edge_distance, vec2(0.0)));
		float haze = smoothstep(fog_range.x, fog_range.y, outside);
		float down = normalize(CAMERA_POSITION_WORLD - world_position).y;
		FOG = vec4(mix(sky_horizon.rgb, sky_below.rgb, smoothstep(0.0, 0.68, down)), haze);
	}
}

void light() {
	float cosine = max(dot(NORMAL, LIGHT), 0.0);
	vec3 incident = LIGHT_COLOR * ATTENUATION / PI;
	DIFFUSE_LIGHT += cosine * incident;
	// Reflection follows the same sun and fixtures as the dock. A wider local
	// lobe lets nearby lamps read as broken reflections across several ripples.
	vec3 half_vector = normalize(LIGHT + VIEW);
	float alignment = max(dot(NORMAL, half_vector), 0.0);
	float reflection = pow(alignment, LIGHT_IS_DIRECTIONAL ? 46.0 : 16.0);
	float shimmer = mix(0.09, LIGHT_IS_DIRECTIONAL ? 0.72 : 0.95, wave_crest);
	SPECULAR_LIGHT += reflection * shimmer * incident * water_coverage * (1.0 - 0.95 * water_contact)
		* smoothstep(0.0, 0.16, cosine);
}
