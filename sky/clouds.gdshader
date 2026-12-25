shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;
// One shell of clouds around the planet, seen from below and from space. Where the
// weather map says "cloudy" more and more puffs join up into a closed blanket.
#include "atmosphere.gdshaderinc"
#include "weather_map.gdshaderinc"

uniform float puff_size = 220.0;   // metres
uniform vec3 drift = vec3(0.0);    // how far the wind has carried the puffs (puffs)
uniform float flash = 0.0;         // lightning
uniform float see_through = 1.0;

varying vec3 world_pos;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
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

float puffs(vec3 p) {
	return noise(p) * 0.55 + noise(p * 2.3 + 5.0) * 0.3 + noise(p * 5.1 + 9.0) * 0.15;
}

// The puffs grow as you back away, so from space they stay clumps instead of
// turning into specks smaller than a pixel. l = how many times they doubled.
float puffs_from(vec3 p, float l) {
	if (l <= 0.0) {
		return puffs(p);
	}
	float s = exp2(floor(l));
	return mix(puffs(p / s), puffs(p / (s * 2.0)), fract(l));
}

void fragment() {
	vec3 dir = normalize(world_pos);
	vec4 air_here = weather_air(dir);
	float dist = distance(world_pos, CAMERA_POSITION_WORLD);
	vec3 p = world_pos / puff_size + drift;
	float l = log2(max(dist * 0.03 / puff_size, 1.0));
	float n = puffs_from(p, l);
	float need = mix(0.80, 0.22, air_here.r) - 0.25 * smoothstep(1.0, 12.0, air_here.g);
	float body = smoothstep(need, need + 0.10, n);
	if (body < 0.004) {
		discard;
	}
	// Lit from the star's side: compare with the puffs a bit towards the star.
	float toward = puffs_from(p + sun_dir * 0.35 * exp2(l), l);
	float bright = clamp(0.80 + (n - toward) * 1.8, 0.45, 1.1);
	float sun_el = dot(sun_dir, dir);
	float day = smoothstep(-0.12, 0.2, sun_el);
	vec3 light = mix(vec3(1.0, 0.55, 0.32), vec3(1.0, 0.97, 0.93), smoothstep(0.0, 0.4, sun_el)) * day;
	bool from_below = dot(CAMERA_POSITION_WORLD - world_pos, dir) < 0.0;
	if (from_below && length(CAMERA_POSITION_WORLD) > length(world_pos)) {
		discard;   // seen from space, this is the far side
	}
	if (from_below) {
		// Thick rain clouds let little light through their bottom.
		float thick = body * (0.25 * air_here.r + 0.55 * clamp(air_here.g / 15.0, 0.0, 1.0));
		bright *= 1.0 - thick;
		light *= 1.0 - 0.85 * eclipse;
	}
	vec3 col = light * bright + vec3(0.006, 0.008, 0.014) + vec3(0.7, 0.75, 1.0) * flash;
	vec3 look = normalize(world_pos - CAMERA_POSITION_WORLD);
	// Far clouds melt into the haze near the horizon.
	float haze = air * smoothstep(0.35, 0.03, abs(dot(look, up_dir)));
	col = mix(col, atmosphere(look), haze * 0.75);
	ALBEDO = col;
	ALPHA = body * mix(0.93, 0.35, haze * 0.6) * see_through;
}
