shader_type spatial;
render_mode unshaded, cull_back, shadows_disabled, fog_disabled;
// Puffy 3D clouds for the view from far away. One mesh: a ball whose corners are pushed
// up into round lumps where the weather map has clouds, and thrown away everywhere else.
// All the work is done per corner, a pixel costs next to nothing.
#include "weather_map.gdshaderinc"
#include "puffy_clouds.gdshaderinc"

uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);
uniform float eclipse = 0.0;

varying vec3 lit;
varying float edge;

void vertex() {
	vec3 dir = ball(VERTEX);
	vec3 slope;
	float rain = 0.0;
	float h = dot(dir, eye_dir) < horizon ? -2.0 : lumps(dir, slope, rain);
	edge = max(h, -0.4);   // (a smoother rim between two corners)
	if (h < -0.9) {
		VERTEX = vec3(0.0);   // no cloud here: a triangle without a size, never drawn
	} else {
		// Steep at the rim, flat on top.
		float up = sqrt(max(h, 0.0) + 0.0004);
		VERTEX = dir * (planet_radius + base_height + up * lump_size * tallness * grown);
		vec3 n = normalize(dir - slope * tallness * 0.5 / max(up, 0.18));
		float sun = dot(n, sun_dir);
		float day = smoothstep(-0.25, 0.25, dot(dir, sun_dir));
		vec3 shade = mix(vec3(0.045, 0.045, 0.13), vec3(0.20, 0.25, 0.50), day);
		vec3 bright = mix(vec3(0.95, 0.62, 0.50), vec3(0.90, 0.93, 0.98), smoothstep(0.0, 0.4, dot(dir, sun_dir)));
		lit = mix(shade, bright, smoothstep(-0.3, 1.15, sun + 0.35 * (up - 0.6)) * day);
		lit *= (1.0 - 0.25 * smoothstep(3.0, 15.0, rain)) * (1.0 - 0.8 * eclipse * day);
	}
}

void fragment() {
	if (edge < -0.05) {
		discard;
	}
	ALBEDO = lit;
}
