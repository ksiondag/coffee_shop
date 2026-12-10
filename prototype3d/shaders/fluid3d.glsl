#[compute]
#version 450

// AI-SLOP PROTOTYPE: low-res 3D liquid under the latte surface.
// Grid is in cell units: x/z span the cup, y is depth (y = N.y is the surface).
// velocity.xyz is in cells/sec, velocity.w is "milk below the crema".
// One shader, many passes, picked by mode.

layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;

layout(rgba32f, set = 0, binding = 0) uniform restrict readonly image3D vel_in;
layout(rgba32f, set = 0, binding = 1) uniform restrict writeonly image3D vel_out;
layout(rgba32f, set = 0, binding = 2) uniform restrict readonly image3D p_in;
layout(rgba32f, set = 0, binding = 3) uniform restrict writeonly image3D p_out;
layout(rgba32f, set = 0, binding = 4) uniform image3D div_img;

layout(push_constant, std430) uniform Params {
	vec4 p0;        // mode, dt, damping, buoyancy
	vec4 jet_pos;   // entry point on the surface (cells), active
	vec4 jet_vel;   // jet velocity (cells/s), jet radius (cells)
	vec4 jet_extra; // penetration (cells), coupling (1/s), milk rate, cup taper
	vec4 misc;      // milk decay (1/s), fill level (0..1 of rim), spin change dw (rad/s)
} pc;

const int MODE_FORCE = 0;
const int MODE_ADVECT = 1;
const int MODE_DIVERGENCE = 2;
const int MODE_JACOBI = 3;
const int MODE_GRADIENT = 4;

ivec3 N;

// Bowl-shaped cup: radius shrinks toward the bottom (t = 0). The grid spans
// floor..liquid surface, so t is scaled by the fill level to get the rim
// fraction used by the cup profile.
bool is_fluid(ivec3 c) {
	if (any(lessThan(c, ivec3(0))) || any(greaterThanEqual(c, N))) {
		return false;
	}
	float t = (float(c.y) + 0.5) / float(N.y) * pc.misc.y;
	float r = sqrt(max(1.0 - (1.0 - t) * (1.0 - t) * pc.jet_extra.w, 0.0));
	vec2 d = (vec2(c.xz) + 0.5) / vec2(N.xz) * 2.0 - 1.0;
	return length(d) <= r;
}

vec4 sample_vel(vec3 pos) {
	vec3 st = pos - 0.5;
	ivec3 b = ivec3(floor(st));
	vec3 f = st - vec3(b);
	vec4 result = vec4(0.0);
	for (int i = 0; i < 8; i++) {
		ivec3 o = ivec3(i & 1, (i >> 1) & 1, (i >> 2) & 1);
		ivec3 c = clamp(b + o, ivec3(0), N - 1);
		vec3 w3 = mix(1.0 - f, f, vec3(o));
		result += imageLoad(vel_in, c) * (w3.x * w3.y * w3.z);
	}
	return result;
}

// Neumann pressure at walls/lid: a solid neighbour mirrors the centre value
float p_at(ivec3 c, float center) {
	return is_fluid(c) ? imageLoad(p_in, c).x : center;
}

void main() {
	N = imageSize(div_img);
	ivec3 c = ivec3(gl_GlobalInvocationID);
	if (any(greaterThanEqual(c, N))) {
		return;
	}
	int mode = int(pc.p0.x);
	float dt = pc.p0.y;
	bool fluid = is_fluid(c);
	const ivec3 X = ivec3(1, 0, 0);
	const ivec3 Y = ivec3(0, 1, 0);
	const ivec3 Z = ivec3(0, 0, 1);

	if (mode == MODE_FORCE) {
		vec4 v = imageLoad(vel_in, c);
		if (!fluid) {
			imageStore(vel_out, c, vec4(0.0));
			return;
		}
		// Damping, milk slowly mixing away, milk buoyancy
		v.xyz /= 1.0 + pc.p0.z * dt;
		v.w /= 1.0 + pc.misc.x * dt;
		v.y += pc.p0.w * v.w * dt;
		// Mug spin change: liquid keeps its rotation, so it counter-rotates in the mug frame
		vec2 r = vec2(c.xz) + 0.5 - vec2(N.xz) * 0.5;
		v.x -= pc.misc.z * r.y;
		v.z += pc.misc.z * r.x;
		if (pc.jet_pos.w > 0.5) {
			// Jet continues along its impact direction, fading with penetration depth
			vec3 p = vec3(c) + 0.5;
			vec3 D = normalize(pc.jet_vel.xyz);
			vec3 rel = p - pc.jet_pos.xyz;
			float s = dot(rel, D);
			vec3 perp = rel - s * D;
			float r = pc.jet_vel.w;
			float pen = max(pc.jet_extra.x, 0.01);
			float w = exp(-dot(perp, perp) / (r * r)) * (s > -r ? exp(-max(s, 0.0) / pen) : 0.0);
			float a = clamp(w * pc.jet_extra.y * dt, 0.0, 1.0);
			v.xyz = mix(v.xyz, pc.jet_vel.xyz, a);
			v.w = min(v.w + w * pc.jet_extra.z * dt, 1.0);
		}
		imageStore(vel_out, c, v);
	} else if (mode == MODE_ADVECT) {
		if (!fluid) {
			imageStore(vel_out, c, vec4(0.0));
			return;
		}
		vec4 v = imageLoad(vel_in, c);
		imageStore(vel_out, c, sample_vel(vec3(c) + 0.5 - dt * v.xyz));
	} else if (mode == MODE_DIVERGENCE) {
		if (!fluid) {
			imageStore(div_img, c, vec4(0.0));
			return;
		}
		// Walls and the flat lid (surface) reflect the normal component
		vec3 v = imageLoad(vel_in, c).xyz;
		float l = is_fluid(c - X) ? imageLoad(vel_in, c - X).x : -v.x;
		float r = is_fluid(c + X) ? imageLoad(vel_in, c + X).x : -v.x;
		float d = is_fluid(c - Y) ? imageLoad(vel_in, c - Y).y : -v.y;
		float u = is_fluid(c + Y) ? imageLoad(vel_in, c + Y).y : -v.y;
		float b = is_fluid(c - Z) ? imageLoad(vel_in, c - Z).z : -v.z;
		float f = is_fluid(c + Z) ? imageLoad(vel_in, c + Z).z : -v.z;
		imageStore(div_img, c, vec4(0.5 * (r - l + u - d + f - b), 0.0, 0.0, 0.0));
	} else if (mode == MODE_JACOBI) {
		if (!fluid) {
			imageStore(p_out, c, vec4(0.0));
			return;
		}
		float pc_ = imageLoad(p_in, c).x;
		float sum = p_at(c - X, pc_) + p_at(c + X, pc_) + p_at(c - Y, pc_)
			+ p_at(c + Y, pc_) + p_at(c - Z, pc_) + p_at(c + Z, pc_);
		float p = (sum - imageLoad(div_img, c).x) / 6.0;
		imageStore(p_out, c, vec4(p, 0.0, 0.0, 0.0));
	} else if (mode == MODE_GRADIENT) {
		if (!fluid) {
			imageStore(vel_out, c, vec4(0.0));
			return;
		}
		float pc_ = imageLoad(p_in, c).x;
		vec3 grad = vec3(
			p_at(c + X, pc_) - p_at(c - X, pc_),
			p_at(c + Y, pc_) - p_at(c - Y, pc_),
			p_at(c + Z, pc_) - p_at(c - Z, pc_)
		);
		vec4 v = imageLoad(vel_in, c);
		v.xyz -= 0.5 * grad;
		imageStore(vel_out, c, v);
	}
}
