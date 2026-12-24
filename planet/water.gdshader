shader_type spatial;
// Water that rises and falls with the tide. Same formula as SkySystem.tide_at(),
// so what you see is what you swim in. Only water at sea level moves; rivers
// above it stay put.
uniform float planet_radius = 1200.0;
uniform vec4 tide[3];  // xyz = direction to the moon / star, w = tide height (m)

void vertex() {
	float r = length(VERTEX);
	if (abs(r - planet_radius) < 0.01 + planet_radius * 1.0e-6) {
		vec3 n = VERTEX / r;
		float h = 0.0;
		for (int i = 0; i < 3; i++) {
			float c = dot(n, tide[i].xyz);
			h += tide[i].w * (1.5 * c * c - 0.5);
		}
		VERTEX += n * h;
	}
}

vec3 to_linear(vec3 c) {
	return mix(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, lessThan(c, vec3(0.04045)));
}

void fragment() {
	ALBEDO = to_linear(COLOR.rgb);
	ALPHA = COLOR.a;
	ROUGHNESS = 0.3;
	SPECULAR = 0.35;
}
