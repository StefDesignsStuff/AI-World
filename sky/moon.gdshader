shader_type spatial;
render_mode unshaded, shadows_disabled;
// Lit only by the star, so the phases come out by themselves.
#include "atmosphere.gdshaderinc"

varying vec3 world_normal;
varying vec3 world_pos;

void vertex() {
	world_normal = normalize(mat3(MODEL_MATRIX) * NORMAL);
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	float lit = max(dot(normalize(world_normal), sun_dir), 0.0);
	ALBEDO = COLOR.rgb * (lit * 1.1 + 0.012) + atmosphere(normalize(world_pos - CAMERA_POSITION_WORLD));
}
