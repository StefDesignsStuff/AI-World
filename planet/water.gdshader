shader_type spatial;
// Water that rises and falls. The sea moves with the tide (same formula as
// SkySystem.tide_at()), rivers above it with the rain (same map as
// Weather.river_rise_at()), so what you see is what you swim in.
#include "res://sky/weather_map.gdshaderinc"

uniform float planet_radius = 1200.0;
uniform vec4 tide[3];  // xyz = direction to the moon / star, w = tide height (m)

// The sea glows at night, most where something stirs it.
uniform vec3 star_dir = vec3(0.0, 1.0, 0.0);
uniform float sea_glow = 0.0;
uniform vec4 stirred[8];  // xyz = where, w = how much

varying vec3 world_pos;

void vertex() {
	float r = length(VERTEX);
	vec3 n = VERTEX / r;
	float level = r - planet_radius;
	if (abs(level) < 0.01 + planet_radius * 1.0e-6 && UV.x < 0.001) {
		float h = 0.0;
		for (int i = 0; i < 3; i++) {
			float c = dot(n, tide[i].xyz);
			h += tide[i].w * (1.5 * c * c - 0.5);
		}
		VERTEX += n * h;
	} else {
		float rise = weather_air(n).a * smoothstep(0.0, 1.5, level);
		// Floods thin out away from the river (Planet.flood_share()).
		VERTEX += n * (rise > 0.0 ? rise * (1.0 - UV.x) : rise);
	}
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

vec3 to_linear(vec3 c) {
	return mix(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, lessThan(c, vec3(0.04045)));
}

float hash(vec3 p) {
	p = fract(p * vec3(0.1031, 0.1030, 0.0973));
	p += dot(p, p.yxz + 33.33);
	return fract((p.x + p.y) * p.z);
}

float noise(vec3 p) {
	vec3 i = floor(p);
	vec3 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(hash(i), hash(i + vec3(1, 0, 0)), f.x), mix(hash(i + vec3(0, 1, 0)), hash(i + vec3(1, 1, 0)), f.x), f.y),
			mix(mix(hash(i + vec3(0, 0, 1)), hash(i + vec3(1, 0, 1)), f.x), mix(hash(i + vec3(0, 1, 1)), hash(i + vec3(1, 1, 1)), f.x), f.y), f.z);
}

void fragment() {
	ALBEDO = to_linear(COLOR.rgb);
	ALPHA = COLOR.a;
	ROUGHNESS = 0.3;
	SPECULAR = 0.35;
	vec3 up = normalize(world_pos);
	float night = 1.0 - smoothstep(-0.12, 0.1, dot(star_dir, up));
	bool salty = COLOR.r < 0.13;   // Planet.OCEAN_COLOR, not FRESH_COLOR
	if (sea_glow * night > 0.01 && salty) {
		float far = distance(world_pos, CAMERA_POSITION_WORLD);
		// Big drifting patches; close by, thin bright wave lines inside them.
		float patchy = smoothstep(0.45, 0.8, noise(world_pos / 45.0 + TIME * 0.01));
		float wave = 1.0 - abs(noise(world_pos * 0.55 + vec3(TIME * 0.25, 0.0, TIME * 0.18)) * 2.0 - 1.0);
		wave = mix(pow(wave, 9.0), 0.22, smoothstep(40.0, 200.0, far));
		float glow = patchy * wave * 0.5;
		for (int i = 0; i < 8; i++) {
			float d = distance(world_pos, stirred[i].xyz);
			glow += stirred[i].w * exp(-d * d * 0.35) * (0.5 + wave);
		}
		EMISSION = vec3(0.05, 0.65, 1.0) * glow * night * sea_glow * mix(1.0, 0.08, smoothstep(400.0, 3000.0, far));
	}
}
