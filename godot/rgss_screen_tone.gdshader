shader_type canvas_item;
render_mode unshaded;

#define RGSS_TONE_PASS
#ifdef RGSS_TONE_PASS
uniform sampler2D screen : hint_screen_texture, filter_nearest, repeat_disable;
uniform vec4 tone = vec4(0.0);
#endif

void fragment() {
#ifdef RGSS_TONE_PASS
	vec3 pixel = texture(screen, SCREEN_UV).rgb;
	float gray = dot(pixel, vec3(0.299, 0.587, 0.114));
	COLOR = vec4(clamp(mix(pixel, vec3(gray), tone.a) + tone.rgb, vec3(0.0), vec3(1.0)), 1.0);
#else
	// Under dialogue, flash and authored screen tone. This variant needs no back-buffer copy.
	vec2 radius = (UV - vec2(0.5)) * 2.0;
	float corners = smoothstep(0.36, 1.82, dot(radius, radius));
	COLOR = vec4(0.012, 0.017, 0.022, 0.17 * corners);
#endif
}
