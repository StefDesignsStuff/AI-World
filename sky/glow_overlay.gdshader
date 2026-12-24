shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, shadows_disabled, cull_disabled;
// Drawn on top of the fungi and corals: their own soft light, only at night.
uniform vec3 star_dir = vec3(0.0, 1.0, 0.0);
uniform float strength = 1.0;

varying vec3 world_pos;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	VERTEX *= 1.001;
}

void fragment() {
	vec3 up = normalize(world_pos);
	float night = 1.0 - smoothstep(-0.12, 0.1, dot(star_dir, up));
	if (night * strength < 0.01) {
		discard;
	}
	// The pale gills under the cap glow most, the stem hardly.
	float pale = smoothstep(0.25, 0.8, min(COLOR.r, min(COLOR.g, COLOR.b)));
	float under = 0.35 + 0.65 * smoothstep(0.2, -0.7, dot(normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz), up));
	float slow = 0.8 + 0.2 * sin(TIME * 0.5 + dot(world_pos, vec3(0.13, 0.17, 0.11)));
	vec3 hue = mix(COLOR.rgb, vec3(0.15, 0.9, 0.65), 0.7);
	ALBEDO = hue * (0.05 + 0.42 * under * (0.3 + 0.7 * pale)) * night * strength * slow;
}
