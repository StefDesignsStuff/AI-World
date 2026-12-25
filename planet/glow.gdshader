shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_back, shadows_disabled;
// A soft blue glow around the planet, seen from space (a shell a little bigger
// than the planet). Fades away as you come down to the ground.
uniform float planet_radius = 1200.0;
uniform float shell_radius = 1260.0;
uniform vec3 glow_color : source_color = vec3(0.30, 0.58, 1.0);
uniform float strength = 0.7;
uniform vec3 star_dir = vec3(0.0, 1.0, 0.0);

varying vec3 local_n;   // planet frame, like star_dir
varying vec3 world_pos;

void vertex() {
	local_n = normalize(VERTEX);
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec3 cam = CAMERA_POSITION_WORLD;
	vec3 centre = NODE_POSITION_WORLD;
	vec3 ray = normalize(world_pos - cam);
	// How close the line of sight passes to the planet's centre.
	float h = length(cross(centre - cam, ray));
	float a;
	if (h > planet_radius) {
		float t = clamp((h - planet_radius) / (shell_radius - planet_radius), 0.0, 1.0);
		a = (1.0 - t) * (1.0 - t);   // thick air just above the edge, thinning out
	} else {
		a = exp(-(planet_radius - h) / (planet_radius * 0.03)) * 0.7;   // haze on the rim
	}
	float cam_h = length(cam - centre) / planet_radius;
	float from_space = smoothstep(1.12, 1.5, cam_h);
	float lit = 0.2 + 0.8 * smoothstep(-0.3, 0.4, dot(local_n, star_dir));
	ALBEDO = glow_color * a * strength * from_space * lit;
}
