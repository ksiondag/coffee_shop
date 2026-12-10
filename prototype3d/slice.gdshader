shader_type spatial;
render_mode unshaded, cull_disabled, depth_test_disabled;

// Cross-section through the 3D liquid, drawn on top of the mug.
// volume: xyz = velocity (cells/s), w = milk. Grid y spans floor..rim.
uniform sampler3D volume : filter_nearest, repeat_disable;
uniform mat4 world_to_local;
uniform float radius = 0.074;
uniform float floor_y = 0.096;
uniform float rim_y = 0.186;
uniform float taper = 0.78;
uniform float level_y = 0.17;
// Fill level (0..1 of rim height): the 3D grid spans floor..surface
uniform float level = 1.0;
uniform float velocity_scale = 0.08;

varying vec3 local_pos;

void vertex() {
	local_pos = (world_to_local * MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	float t = (local_pos.y - floor_y) / (rim_y - floor_y);
	float r = sqrt(max(1.0 - (1.0 - t) * (1.0 - t) * taper, 0.0));
	vec2 xz = local_pos.xz / (2.0 * radius) + 0.5;
	if (length(xz * 2.0 - 1.0) > r || t < 0.0 || local_pos.y > level_y) {
		discard;
	}
	vec4 v = texture(volume, vec3(xz.x, t / level, xz.y));
	vec3 col = vec3(0.12, 0.06, 0.03);
	col = mix(col, vec3(0.9, 0.9, 0.85), clamp(v.w, 0.0, 1.0));
	// Up = red, down = blue, sideways speed adds green
	float up = v.y * velocity_scale;
	col += vec3(max(up, 0.0), 0.0, max(-up, 0.0));
	col.g += length(v.xz) * velocity_scale * 0.15;
	ALBEDO = col;
}
