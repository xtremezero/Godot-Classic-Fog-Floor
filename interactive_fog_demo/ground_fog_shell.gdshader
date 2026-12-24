shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_back, unshaded;

uniform sampler2D sim_tex : filter_linear, repeat_disable;
uniform sampler2D noise_tex : filter_linear_mipmap, repeat_enable;
uniform sampler2D depth_texture : hint_depth_texture, filter_linear_mipmap, repeat_disable;

uniform vec2 shell_center_xz = vec2(0.0, 0.0);
uniform float shell_size = 18.0;

// Linear defaults calibrated to soft warm-cream crests & cool slate-gray undersides
uniform vec3 fog_lit_color : source_color = vec3(0.57, 0.55, 0.50);
uniform vec3 fog_shadow_color : source_color = vec3(0.14, 0.145, 0.155);
uniform vec3 sun_dir = vec3(0.45, 0.72, 0.52);

uniform float noise_scale = 0.15;
uniform float drift_speed = 0.025;
uniform float flow_warp_strength = 0.85;

uniform float coverage_low : hint_range(0.0, 0.9) = 0.24;
uniform float coverage_high : hint_range(0.1, 1.0) = 0.68;

uniform float base_wobble_height = 0.14;
uniform float wake_ridge_height = 0.24;
uniform float volume_thickness = 0.54;
uniform float density_multiplier = 1.02;
uniform float fog_opacity : hint_range(0.0, 1.0) = 0.94;

uniform float soft_depth_fade = 0.45;
uniform float edge_cling_strength : hint_range(0.0, 1.0) = 0.14;

const float REST_DENS = 0.60;

varying vec3 v_world_pos;

vec2 world_to_sim_uv(vec2 xz) {
	return (xz - shell_center_xz) / shell_size + 0.5;
}

vec2 decode_vel(vec2 gb) {
	return clamp((gb * 255.0 - 128.0) / 127.0, -1.0, 1.0);
}

float sample_cloud_lod(vec2 xz) {
	vec2 uv1 = xz * noise_scale + vec2(TIME * drift_speed, TIME * drift_speed * 0.42);
	vec2 uv2 = xz * (noise_scale * 2.1) - vec2(TIME * drift_speed * 0.6, -TIME * drift_speed * 0.35);
	float n = textureLod(noise_tex, uv1, 0.0).r * 0.72 + textureLod(noise_tex, uv2, 0.0).r * 0.28;
	return smoothstep(coverage_low, coverage_high, n);
}

float sample_cloud(vec2 xz, vec2 sim_vel) {
	vec2 warped = xz - sim_vel * flow_warp_strength;
	vec2 uv1 = warped * noise_scale + vec2(TIME * drift_speed, TIME * drift_speed * 0.42);
	vec2 uv2 = warped * (noise_scale * 2.1) - vec2(TIME * drift_speed * 0.6, -TIME * drift_speed * 0.35);
	float n = texture(noise_tex, uv1).r * 0.72 + texture(noise_tex, uv2).r * 0.28;
	return smoothstep(coverage_low, coverage_high, n);
}

void vertex() {
	vec3 world_base = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec2 sim_uv_v = clamp(world_to_sim_uv(world_base.xz), vec2(0.004), vec2(0.996));
	vec4 sim = textureLod(sim_tex, sim_uv_v, 0.0);

	float sim_dens = sim.r;
	vec2 sim_vel = decode_vel(sim.gb);
	float fog_presence = smoothstep(0.03, 0.52, sim_dens);
	float ridge_boost = clamp((sim_dens - REST_DENS) / (1.0 - REST_DENS), 0.0, 1.0);

	float cloud_h = sample_cloud_lod(world_base.xz - sim_vel * 0.40);
	float wobble = (cloud_h - 0.35) * base_wobble_height * fog_presence
		+ ridge_boost * wake_ridge_height
		- (1.0 - fog_presence) * 0.24;

	// Hard clamp so vertices can never fly above nearby props
	wobble = clamp(wobble, -0.32, 0.34);

	VERTEX.xz += sim_vel * 0.12 * (0.35 + cloud_h);
	VERTEX.y += wobble;

	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	// 1. Soft depth fade over floor & nearby objects (water-foam / old-school fog math)
	float depth_raw = texture(depth_texture, SCREEN_UV).x;
	#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	vec3 ndc = vec3(SCREEN_UV, depth_raw) * 2.0 - 1.0;
	#else
	vec3 ndc = vec3(SCREEN_UV * 2.0 - 1.0, depth_raw);
	#endif
	vec4 view_pos = INV_PROJECTION_MATRIX * vec4(ndc, 1.0);
	view_pos.xyz /= view_pos.w;
	float scene_depth = -view_pos.z;
	float surface_depth = -VERTEX.z;
	float depth_diff = max(0.0, scene_depth - surface_depth);
	float depth_fade = smoothstep(0.0, max(soft_depth_fade, 0.01), depth_diff);
	float cling = smoothstep(soft_depth_fade * 0.95, soft_depth_fade * 0.14, depth_diff) * depth_fade;

	// 2. Smooth 8-slice parallax raymarch inside the single shell mesh
	vec3 ray_ws = normalize(v_world_pos - CAMERA_POSITION_WORLD);
	float denom = max(-ray_ws.y, 0.34);
	const int STEPS = 8;
	vec2 step_xz = (ray_ws.xz / denom) * (volume_thickness / float(STEPS));
	vec2 sun_xz = normalize(sun_dir.xz + vec2(1e-4, 0.0));

	vec3 accum_col = vec3(0.0);
	float accum_alpha = 0.0;

	for (int i = 0; i < STEPS; i++) {
		float t = (float(i) + 0.5) / float(STEPS);
		vec2 sample_xz = v_world_pos.xz + step_xz * (float(i) * 0.9);
		vec2 sim_uv = world_to_sim_uv(sample_xz);

		float in_bounds = step(0.0, sim_uv.x) * step(sim_uv.x, 1.0)
			* step(0.0, sim_uv.y) * step(sim_uv.y, 1.0);

		vec4 sim = texture(sim_tex, clamp(sim_uv, vec2(0.004), vec2(0.996)));
		float sim_dens = sim.r;
		vec2 sim_vel = decode_vel(sim.gb);

		float fog_presence = smoothstep(0.03, 0.52, sim_dens);
		float ridge_boost = clamp((sim_dens - REST_DENS) / (1.0 - REST_DENS), 0.0, 1.0);

		float cloud_h = sample_cloud(sample_xz, sim_vel);
		float h_total = max(0.0, cloud_h * 0.92 + ridge_boost * 0.55) * fog_presence;

		float slice_level = 0.92 - t * 0.80;
		float slice_dens = smoothstep(slice_level - 0.18, slice_level + 0.18, h_total)
			* density_multiplier * in_bounds;

		float shadow_cloud = sample_cloud(sample_xz + sun_xz * 0.48, sim_vel);
		float shadow_h = max(0.0, shadow_cloud * 0.92 + ridge_boost * 0.38) * fog_presence;
		float lit = clamp((h_total - shadow_h) * 2.8 + 0.58 - t * 0.42, 0.0, 1.0);
		vec3 slice_col = mix(fog_shadow_color, fog_lit_color, smoothstep(0.0, 1.0, lit));

		float a = clamp(slice_dens * 0.44, 0.0, 1.0);
		accum_col += (1.0 - accum_alpha) * slice_col * a;
		accum_alpha += (1.0 - accum_alpha) * a;
	}

	vec3 final_col = accum_col / max(accum_alpha, 0.001);
	final_col = mix(final_col, fog_lit_color, cling * edge_cling_strength * 0.40);

	float edge_fade = smoothstep(0.0, 0.08, min(min(UV.x, 1.0 - UV.x), min(UV.y, 1.0 - UV.y)));
	float final_alpha = clamp((accum_alpha + cling * edge_cling_strength * 0.20) * fog_opacity, 0.0, 1.0);
	final_alpha *= depth_fade * edge_fade;

	ALBEDO = final_col;
	ALPHA = final_alpha;
}
