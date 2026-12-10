shader_type spatial;
render_mode cull_disabled;

// World-level quad through a vessel's liquid plane, clipped to the inside.
// For the mug, the dye texture is mapped in mug-local xz, so the latte pattern
// stays attached to the mug and turns with it.

uniform mat4 world_to_local;
uniform float radius = 0.074;
uniform float floor_y = 0.096;
uniform float rim_y = 0.186;
uniform float taper = 0.78;

uniform bool use_dye = false;
// Dye from FluidFields: r = amount of milk on the surface
uniform sampler2D dye : filter_linear, repeat_disable;
// From Fluid3D: r = total surface source (1/s), g = 3D part, b = milk just below
uniform sampler2D sources : filter_linear, repeat_disable;
uniform vec3 coffee_color : source_color = vec3(0.29, 0.118, 0.059);
uniform vec3 milk_color : source_color = vec3(0.97, 0.93, 0.85);
uniform float source_display_scale = 1.0;
// 0 latte, 1 sources/sinks, 2 milk under surface
uniform int view_mode = 0;

varying vec3 local_pos;

void vertex() {
	local_pos = (world_to_local * MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	float t = clamp((local_pos.y - floor_y) / (rim_y - floor_y), 0.0, 1.0);
	float r = radius * sqrt(max(1.0 - (1.0 - t) * (1.0 - t) * taper, 0.0));
	float rr = length(local_pos.xz);
	if (rr > r || local_pos.y > rim_y || local_pos.y < floor_y) {
		discard;
	}
	vec3 col = milk_color;
	float milk = 1.0;
	if (use_dye) {
		vec2 uv = local_pos.xz / (2.0 * radius) + 0.5;
		milk = clamp(texture(dye, uv).r, 0.0, 1.0);
		col = mix(coffee_color, milk_color, milk);
		// Darker crema ring at the cup wall
		float edge = smoothstep(0.75, 1.0, rr / r);
		col *= mix(1.0, 0.7, edge * (1.0 - milk));

		vec4 s = texture(sources, uv);
		if (view_mode == 1) {
			float v = s.r * source_display_scale;
			vec3 grey = vec3(dot(col, vec3(0.3, 0.6, 0.1))) * 0.5;
			col = grey + vec3(max(v, 0.0), 0.0, max(-v, 0.0));
		} else if (view_mode == 2) {
			col = mix(coffee_color * 0.4, vec3(0.3, 0.8, 1.0), clamp(s.b, 0.0, 1.0));
		}
	}
	ALBEDO = col;
	ROUGHNESS = mix(0.25, 0.5, milk);
	SPECULAR = 0.4;
}
