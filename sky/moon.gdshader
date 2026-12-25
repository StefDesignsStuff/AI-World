shader_type spatial;
render_mode unshaded, shadows_disabled;
// Lit only by the star, so the phases come out by themselves.
#include "atmosphere.gdshaderinc"

instance uniform float in_shadow = 0.0;  // 1 = the planet blocks its light (lunar eclipse)

varying vec3 world_normal;
varying vec3 world_pos;

void vertex() {
	world_normal = normalize(mat3(MODEL_MATRIX) * NORMAL);
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	float lit = max(dot(normalize(world_normal), sun_dir), 0.0);
	// In the planet's shadow only a little red light, bent through the air, is left.
	vec3 light = mix(vec3(1.1), vec3(0.16, 0.045, 0.02), in_shadow);
	ALBEDO = COLOR.rgb * (lit * light + 0.012) + atmosphere(normalize(world_pos - CAMERA_POSITION_WORLD));
}
