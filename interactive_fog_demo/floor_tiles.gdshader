shader_type spatial;

uniform float tile_scale = 0.85;
uniform vec3 tile_color_a : source_color = vec3(0.49, 0.49, 0.47);
uniform vec3 tile_color_b : source_color = vec3(0.42, 0.42, 0.41);
uniform vec3 grout_color : source_color = vec3(0.18, 0.18, 0.17);

varying vec3 v_world_pos;

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

void vertex() {
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 p = v_world_pos.xz * tile_scale;
	vec2 cell = floor(p);
	vec2 f = fract(p);

	float checker = mod(cell.x + cell.y, 2.0);
	float tile_var = (hash21(cell) - 0.5) * 0.06;
	float grain = (hash21(floor(p * 24.0)) - 0.5) * 0.025;

	vec2 edge = min(f, 1.0 - f);
	float grout = 1.0 - smoothstep(0.015, 0.036, min(edge.x, edge.y));

	vec3 base_col = mix(tile_color_a, tile_color_b, checker) + vec3(tile_var + grain);
	ALBEDO = mix(base_col, grout_color, grout);
	ROUGHNESS = mix(0.68, 0.94, grout);
	SPECULAR = 0.25;
}
