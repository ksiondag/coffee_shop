shader_type spatial;
render_mode unshaded, cull_disabled, depth_test_disabled;

// Cross-section through the 3D liquid. Cup must sit at the world origin, unscaled.
// volume: xyz = velocity (cells/s), w = milk
uniform sampler3D volume : filter_nearest, repeat_disable;
uniform float cup_radius = 0.072;
uniform float surface_y = 0.172;
uniform float bottom_y = 0.096;
uniform float cup_taper = 0.8;
uniform float velocity_scale = 0.08;

varying vec3 world_pos;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 xz = world_pos.xz / (2.0 * cup_radius) + 0.5;
	float t = (world_pos.y - bottom_y) / (surface_y - bottom_y);
	float r = sqrt(max(1.0 - (1.0 - t) * (1.0 - t) * cup_taper, 0.0));
	if (length(xz * 2.0 - 1.0) > r || t < 0.0 || t > 1.0) {
		discard;
	}
	vec4 v = texture(volume, vec3(xz.x, t, xz.y));
	vec3 col = vec3(0.12, 0.06, 0.03);
	col = mix(col, vec3(0.9, 0.9, 0.85), clamp(v.w, 0.0, 1.0));
	// Up = red, down = blue, speed adds green
	float up = v.y * velocity_scale;
	col += vec3(max(up, 0.0), 0.0, max(-up, 0.0));
	col.g += length(v.xz) * velocity_scale * 0.15;
	ALBEDO = col;
}
