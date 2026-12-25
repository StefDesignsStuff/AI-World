// The weather map (see weather.gd), sampled the same way as Weather._read().
uniform sampler2D air_then : filter_linear, repeat_enable;  // r cloud, g rain, b wet, a river rise
uniform sampler2D air_next : filter_linear, repeat_enable;
uniform float air_blend = 0.0;
uniform vec4 air_forced = vec4(0.0);   // what the J key shows
uniform float air_force = 0.0;         // 1 = show that instead

vec4 weather_air(vec3 dir) {
	const float PI_ = 3.14159265;
	vec2 uv = vec2(atan(-dir.z, dir.x) / (2.0 * PI_), acos(clamp(dir.y, -1.0, 1.0)) / PI_);
	uv.y = clamp(uv.y, 0.5 / 36.0, 1.0 - 0.5 / 36.0);
	vec4 a = mix(textureLod(air_then, uv, 0.0), textureLod(air_next, uv, 0.0), air_blend);
	return mix(a, air_forced, air_force);
}
