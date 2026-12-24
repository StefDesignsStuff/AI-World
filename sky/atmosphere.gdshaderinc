// Shared by the sky and the moons: the colour of the air in one direction.
// (Moons need it too, otherwise their dark side is a black hole in a blue sky.)
uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);  // direction to the star
uniform vec3 up_dir = vec3(0.0, 1.0, 0.0);   // straight up at the camera
uniform float air = 1.0;                     // 1 = on the ground, 0 = in space
uniform float eclipse = 0.0;                 // share of the star behind a moon
uniform float overcast = 0.0;                // how cloudy it is here

vec3 atmosphere(vec3 dir) {
	float sun_el = dot(sun_dir, up_dir);
	float el = max(dot(dir, up_dir), 0.0);
	float day = smoothstep(-0.2, 0.2, sun_el);
	vec3 col = mix(vec3(0.42, 0.55, 0.66), vec3(0.10, 0.25, 0.52), pow(el, 0.5)) * day;
	// Warm band around the star when it is close to the horizon.
	float low = 1.0 - smoothstep(0.0, 0.35, abs(sun_el));
	float near_sun = pow(max(dot(dir, sun_dir) * 0.5 + 0.5, 0.0), 4.0);
	col += vec3(0.75, 0.27, 0.07) * low * near_sun * pow(1.0 - el, 4.0);
	col += vec3(1.0, 0.7, 0.4) * pow(max(dot(dir, sun_dir), 0.0), 200.0) * 0.4 * day;
	// Under thick clouds the whole sky turns grey.
	float grey = dot(col, vec3(0.3, 0.5, 0.2));
	col = mix(col, vec3(0.95, 1.0, 1.06) * grey * 0.75, overcast * 0.85);
	return col * air * (1.0 - 0.93 * eclipse);
}
