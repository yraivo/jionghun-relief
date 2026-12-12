vec3 decode_pixel_normal(vec3 encoded) {
	// Match the RGB8 flat texel exactly and keep the relief shallow at pixel scale.
	vec2 slope = (encoded.rg * 255.0 - 128.0) / 127.0;
	return vec3(slope * 0.80, max(encoded.b * 2.0 - 1.0, 0.50));
}

// PixelMesh.Atlas: a 32px source tile with two extruded pixels on each edge.
const int TILE_ATLAS_CELL = 32;
const int TILE_ATLAS_GUTTER = 2;
const int TILE_ATLAS_STRIDE = TILE_ATLAS_CELL + 2 * TILE_ATLAS_GUTTER;

ivec2 tile_atlas_inner(ivec2 texel) {
	return texel / TILE_ATLAS_STRIDE * TILE_ATLAS_STRIDE + ivec2(TILE_ATLAS_GUTTER);
}

float frame_alpha(sampler2D sheet, vec2 uv, vec2 cell, vec2 grid) {
	if (any(notEqual(floor(uv * grid), cell))) {
		return 0.0;
	}
	return texture(sheet, uv).a;
}

// Outward silhouette direction in the sprite plane, including holes in the art.
vec2 pixel_outline(sampler2D sheet, vec2 uv, vec2 grid) {
	vec2 texel = 1.0 / vec2(textureSize(sheet, 0));
	vec2 cell = floor(uv * grid);
	vec2 dx = vec2(texel.x, 0.0);
	vec2 dy = vec2(0.0, texel.y);
	return vec2(frame_alpha(sheet, uv - dx, cell, grid) - frame_alpha(sheet, uv + dx, cell, grid),
		frame_alpha(sheet, uv + dy, cell, grid) - frame_alpha(sheet, uv - dy, cell, grid));
}

float contact_ambient(sampler2D field, vec3 point, vec3 origin, vec2 inverse_size) {
	vec2 uv = (point.xz - origin.xz) * inverse_size;
	vec2 contact = texture(field, uv).rg;
	float base = origin.y + contact.g / max(contact.r, 0.001);
	float gap = abs(point.y - base);
	return 1.0 - contact.r * (1.0 - smoothstep(0.055, 0.34, gap));
}

// Truncated directional distances to the silhouette and the current color region.
// Use source texel centers and a fixed radius so animation and zoom use the same relief.
float relief_sample(sampler2D sheet, vec2 point, vec2 low, vec2 high, vec3 color, bool cut_frame) {
	vec2 bounded = clamp(point, low, high);
	if (cut_frame && any(notEqual(bounded, point))) {
		return -0.42;
	}
	vec4 neighbor = texelFetch(sheet, ivec2(bounded), 0);
	if (neighbor.a < 0.5) {
		return -0.42;
	}
	vec3 difference = neighbor.rgb - color;
	return 0.30 * (1.0 - smoothstep(0.002, 0.047, dot(difference, difference)));
}

float relief_slope(sampler2D sheet, vec2 px, vec2 axis, vec2 low, vec2 high, vec3 color, bool cut_frame) {
	float forward = relief_sample(sheet, px + axis, low, high, color, cut_frame);
	float back = relief_sample(sheet, px - axis, low, high, color, cut_frame);
	float far_forward = min(forward, relief_sample(sheet, px + axis * 2.0, low, high, color, cut_frame));
	float far_back = min(back, relief_sample(sheet, px - axis * 2.0, low, high, color, cut_frame));
	return (forward - back) * 0.50 + (far_forward - far_back) * 0.24;
}

vec2 pixel_relief(sampler2D sheet, vec2 uv, vec2 grid, vec3 color, bool cut_frame) {
	vec2 pixels = vec2(textureSize(sheet, 0));
	vec2 px = floor(uv * pixels);
	vec2 cell = floor(uv * grid);
	vec2 low = floor(cell * pixels / grid + 0.01);
	vec2 high = floor((cell + 1.0) * pixels / grid + 0.01) - 1.0;
	return vec2(relief_slope(sheet, px, vec2(1.0, 0.0), low, high, color, cut_frame),
		relief_slope(sheet, px, vec2(0.0, 1.0), low, high, color, cut_frame));
}

vec2 atlas_relief(sampler2D sheet, vec2 uv, vec3 color, bool continuous) {
	ivec2 texel = ivec2(floor(uv * vec2(textureSize(sheet, 0))));
	vec2 low = vec2(tile_atlas_inner(texel));
	vec2 high = low + float(TILE_ATLAS_CELL - 1);
	vec2 px = clamp(vec2(texel), low, high);
	vec2 slope = vec2(relief_slope(sheet, px, vec2(1.0, 0.0), low, high, color, false),
		relief_slope(sheet, px, vec2(0.0, 1.0), low, high, color, false));
	if (continuous) {
		// An atlas cut is not a bevel on a continuous floor. Fade only the
		// component whose stencil would need pixels from the next world tile.
		slope *= smoothstep(vec2(0.0), vec2(2.0), min(px - low, high - px));
	}
	return slope;
}
