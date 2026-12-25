shader_type spatial;
render_mode unshaded, cull_back, shadows_disabled, fog_disabled, depth_draw_never;
// The soft dark patches the puffy clouds throw on the land and sea below them.
#include "weather_map.gdshaderinc"
#include "puffy_clouds.gdshaderinc"

uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);
uniform float strength = 0.6;

varying float dark;

void vertex() {
	vec3 dir = ball(VERTEX);
	// The cloud that shades this spot hangs a bit towards the star.
	vec3 aside = sun_dir - dir * dot(sun_dir, dir);
	vec3 slope;
	float rain;
	float h = dot(dir, eye_dir) < horizon ? -2.0 : lumps(normalize(dir + aside * lump_size * 0.8 / planet_radius), slope, rain);
	dark = smoothstep(-0.2, 0.08, h) * strength * grown * smoothstep(0.0, 0.3, dot(dir, sun_dir));
	VERTEX = h < -0.9 ? vec3(0.0) : dir * (planet_radius + base_height * 0.5);
}

void fragment() {
	ALBEDO = vec3(0.01, 0.02, 0.07);
	ALPHA = dark;
}
