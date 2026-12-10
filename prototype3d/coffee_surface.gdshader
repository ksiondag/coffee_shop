shader_type spatial;
render_mode cull_disabled;

// Dye texture from FluidFields: r/g/b = amount of milk
uniform sampler2D dye : filter_linear, repeat_disable;
// From Fluid3D: r = total surface source (1/s), g = 3D part, b = milk just below
uniform sampler2D sources : filter_linear, repeat_disable;
uniform vec3 coffee_color : source_color = vec3(0.29, 0.118, 0.059);
uniform vec3 milk_color : source_color = vec3(0.97, 0.93, 0.85);
uniform float milk_gain = 1.0;
uniform float source_display_scale = 1.0;
// 0 latte, 1 sources/sinks, 2 milk under surface
uniform int view_mode = 0;

void fragment() {
	// Clip the quad to the cup circle
	vec2 c = UV - 0.5;
	if (length(c) > 0.5) {
		discard;
	}
	float milk = clamp(texture(dye, UV).r * milk_gain, 0.0, 1.0);
	vec3 col = mix(coffee_color, milk_color, milk);
	// Darker crema ring at the cup wall
	float edge = smoothstep(0.38, 0.5, length(c));
	col *= mix(1.0, 0.7, edge * (1.0 - milk));

	vec4 s = texture(sources, UV);
	if (view_mode == 1) {
		float v = s.r * source_display_scale;
		vec3 grey = vec3(dot(col, vec3(0.3, 0.6, 0.1))) * 0.5;
		col = grey + vec3(max(v, 0.0), 0.0, max(-v, 0.0));
	} else if (view_mode == 2) {
		col = mix(coffee_color * 0.4, vec3(0.3, 0.8, 1.0), clamp(s.b, 0.0, 1.0));
	}
	ALBEDO = col;
	ROUGHNESS = mix(0.25, 0.5, milk);
	SPECULAR = 0.4;
}
