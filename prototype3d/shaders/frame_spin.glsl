#[compute]
#version 450

// AI-SLOP PROTOTYPE: the 2D sim lives in the mug's frame. When the mug's spin
// rate changes by dw, the liquid (by inertia) does not, so in the mug frame it
// gets the opposite rigid rotation. Velocity dissipation then slowly spins the
// liquid up with the mug, which stands in for wall friction.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(rgba16f, set = 0, binding = 0) uniform restrict readonly image2D vel_in;
layout(rgba16f, set = 0, binding = 1) uniform restrict writeonly image2D vel_out;

layout(push_constant, std430) uniform Params {
	vec4 p0; // dw (rad/s about the mug's up axis), unused...
} pc;

void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = imageSize(vel_out);
	if (pixel.x >= size.x || pixel.y >= size.y) {
		return;
	}
	// Texture x = mug local x, texture y = mug local z
	vec2 r = vec2(pixel) + 0.5 - vec2(size) * 0.5;
	vec4 v = imageLoad(vel_in, pixel);
	float dw = pc.p0.x;
	v.x -= dw * r.y;
	v.y += dw * r.x;
	imageStore(vel_out, pixel, v);
}
