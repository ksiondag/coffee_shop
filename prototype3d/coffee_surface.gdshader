shader_type spatial;
render_mode cull_disabled;

// Dye texture from FluidFields: r/g/b = amount of milk
uniform sampler2D dye : filter_linear, repeat_disable;
uniform vec3 coffee_color : source_color = vec3(0.29, 0.118, 0.059);
uniform vec3 milk_color : source_color = vec3(0.97, 0.93, 0.85);
uniform float radius = 0.072;
uniform float milk_gain = 1.0;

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
	ALBEDO = col;
	ROUGHNESS = mix(0.25, 0.5, milk);
	SPECULAR = 0.4;
}
