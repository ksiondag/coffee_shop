#[compute]
#version 450

// AI-SLOP PROTOTYPE: couples the 3D liquid to the 2D surface sim.
//
// With a flat rigid lid, mass conservation at the surface says
//   surface divergence = -dw/dy = w(just below) / distance
// so liquid moving up under the surface is a 2D source, and liquid moving down
// is a 2D sink.
//
// mode 0 (sim res): divergence -= S, so after projection div(v) = S.
//                   Also writes S to source_img for display.
// mode 1 (dye res): where S > 0, liquid coming up from below replaces some of
//                   the surface dye with whatever milk is under it.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(rgba32f, set = 0, binding = 0) uniform restrict readonly image3D vel3d;
layout(rgba16f, set = 0, binding = 1) uniform image2D divergence_img;
layout(rgba16f, set = 0, binding = 2) uniform image2D dye_img;
layout(rgba16f, set = 0, binding = 3) uniform restrict writeonly image2D source_img;

layout(push_constant, std430) uniform Params {
	vec4 p0;     // mode, dt, source_gain, surfacing_gain
	vec4 impact; // uv.x, uv.y, floating-milk source strength, radius
	vec4 extra;  // dilution_gain
} pc;

// Bilinear in xz at a fixed y layer
vec4 sample_layer(vec2 uv, int layer) {
	ivec3 N = imageSize(vel3d);
	vec2 st = uv * vec2(N.xz) - 0.5;
	ivec2 b = ivec2(floor(st));
	vec2 f = st - vec2(b);
	ivec2 last = N.xz - 1;
	vec4 a = imageLoad(vel3d, ivec3(clamp(b.x, 0, last.x), layer, clamp(b.y, 0, last.y)));
	vec4 bb = imageLoad(vel3d, ivec3(clamp(b.x + 1, 0, last.x), layer, clamp(b.y, 0, last.y)));
	vec4 c = imageLoad(vel3d, ivec3(clamp(b.x, 0, last.x), layer, clamp(b.y + 1, 0, last.y)));
	vec4 d = imageLoad(vel3d, ivec3(clamp(b.x + 1, 0, last.x), layer, clamp(b.y + 1, 0, last.y)));
	return mix(mix(a, bb, f.x), mix(c, d, f.x), f.y);
}

// Source from the 3D upwelling, 1/s. milk = milk concentration just below.
float source_3d(vec2 uv, out float milk) {
	milk = 0.0;
	if (length(uv - 0.5) > 0.5) {
		return 0.0;
	}
	ivec3 N = imageSize(vel3d);
	// Second layer from the top sits 1.5 cells below the lid
	vec4 v = sample_layer(uv, N.y - 2);
	milk = v.w;
	return v.y / 1.5 * pc.p0.z;
}

// Milk that lands gently stays on top and adds volume: a source at the impact
float source_float(vec2 uv) {
	vec2 d = uv - pc.impact.xy;
	return pc.impact.z * exp(-dot(d, d) / max(pc.impact.w, 1e-6));
}

void main() {
	ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
	int mode = int(pc.p0.x);
	float dt = pc.p0.y;

	if (mode == 0) {
		ivec2 size = imageSize(divergence_img);
		if (pixel.x >= size.x || pixel.y >= size.y) {
			return;
		}
		vec2 uv = (vec2(pixel) + 0.5) / vec2(size);
		float milk;
		float s3 = source_3d(uv, milk);
		float s = s3 + source_float(uv);
		vec4 div = imageLoad(divergence_img, pixel);
		div.x -= s;
		imageStore(divergence_img, pixel, div);
		imageStore(source_img, pixel, vec4(s, s3, milk, 1.0));
	} else {
		ivec2 size = imageSize(dye_img);
		if (pixel.x >= size.x || pixel.y >= size.y) {
			return;
		}
		vec2 uv = (vec2(pixel) + 0.5) / vec2(size);
		float milk;
		float s3 = source_3d(uv, milk);
		if (s3 <= 0.0) {
			return;
		}
		float f = 1.0 - exp(-s3 * dt * pc.extra.x);
		vec4 dye = imageLoad(dye_img, pixel);
		dye.rgb = mix(dye.rgb, vec3(milk * pc.p0.w), f);
		imageStore(dye_img, pixel, dye);
	}
}
