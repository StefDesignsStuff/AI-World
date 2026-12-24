shader_type sky;
// Space with stars, plus the blue air when the camera is near the ground.
#include "atmosphere.gdshaderinc"

uniform mat3 to_space;  // planet frame -> frame of the stars

float hash(vec3 p) {
	p = fract(p * vec3(0.1031, 0.1030, 0.0973));
	p += dot(p, p.yxz + 33.33);
	return fract((p.x + p.y) * p.z);
}

float stars(vec3 dir) {
	vec3 p = dir * 90.0;
	vec3 cell = floor(p);
	float h = hash(cell);
	if (h < 0.93) {
		return 0.0;
	}
	vec3 at = cell + 0.25 + 0.5 * vec3(hash(cell + 7.0), hash(cell + 19.0), hash(cell + 31.0));
	float bright = (h - 0.93) / 0.07;
	return (1.0 - smoothstep(0.03, 0.14, distance(p, at))) * (0.2 + bright * bright);
}

void sky() {
	vec3 air_col = atmosphere(EYEDIR);
	float hidden = clamp(max(air_col.r, max(air_col.g, air_col.b)) * 6.0, 0.0, 1.0);
	COLOR = vec3(0.0015, 0.002, 0.005) + air_col;
	// Total eclipse: the star's own thin glowing air shows around the dark moon.
	float off = acos(clamp(dot(EYEDIR, sun_dir), -1.0, 1.0));
	COLOR += vec3(1.0, 0.85, 0.7) * smoothstep(0.85, 1.0, eclipse) * exp(-off * 45.0) * 1.6 * air;
	if (!AT_CUBEMAP_PASS) {
		COLOR += stars(to_space * EYEDIR) * (1.0 - hidden);
	}
}
