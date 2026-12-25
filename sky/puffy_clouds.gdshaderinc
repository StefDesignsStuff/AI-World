// Where the puffy clouds are and how high they stand: the same sum for the clouds
// (puffy_clouds.gdshader) and their shadows (puffy_shadows.gdshader).
uniform float planet_radius = 1200.0;
uniform float lump_size = 1500.0;    // metres between lumps
uniform float base_height = 420.0;   // metres above the sea
uniform float tallness = 0.6;
uniform float grown = 1.0;           // 0 = flat (near the ground), 1 = full size
uniform vec3 eye_dir = vec3(0.0);     // from the planet's centre to the camera
uniform float horizon = -2.0;        // corners further round than this can't be seen
uniform vec3 carried = vec3(0.0);    // how far the wind has moved the lumps (lumps)

// The mesh is a box; this spreads its corners evenly over a ball.
vec3 ball(vec3 box) {
	return normalize(tan(box * 0.7853982));
}

vec3 hash3(vec3 p) {
	p = fract(p * vec3(0.1031, 0.1030, 0.0973));
	p += dot(p, p.yxz + 33.33);
	return fract((p.xxy + p.yxx) * p.zyx);
}

// Height of the cloud top here (below 0 = clear sky) and which way it slopes.
float lumps(vec3 dir, out vec3 slope, out float rain) {
	vec4 air = weather_air(dir);
	rain = air.g;
	slope = vec3(0.0);
	float cover = smoothstep(0.15, 0.95, air.r + 0.02 * air.g);
	if (cover <= 0.0) {
		return -2.0;
	}
	vec3 p = dir * planet_radius / lump_size;
	// Bend and stretch, so lumps join up into streaks instead of a pile of balls.
	p += 0.9 * sin(p.yzx * 0.37 + vec3(0.0, 2.0, 4.0));
	const vec3 STRETCH = vec3(1.0, 0.62, 1.0);
	p = p * STRETCH + carried;
	vec3 cell = floor(p);
	float sum = 0.0;
	vec3 lean = vec3(0.0);
	for (int x = -1; x <= 1; x++) {
		for (int y = -1; y <= 1; y++) {
			for (int z = -1; z <= 1; z++) {
				vec3 c = cell + vec3(float(x), float(y), float(z));
				vec3 r = hash3(c + 400.0);
				vec3 d = p - c - r;
				float size = 0.25 + 0.75 * fract(r.x * 7.0 + r.y * 13.0);
				float w = exp(9.0 * (size * size * 0.9 - dot(d, d)));
				sum += w;
				lean -= 2.0 * d * w;
			}
		}
	}
	slope = lean / sum * STRETCH;
	slope -= dir * dot(slope, dir);
	return log(sum) / 9.0 + mix(-1.1, 0.06, cover);
}
