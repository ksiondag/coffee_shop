extends RefCounted

# AI-SLOP PROTOTYPE: low-res 3D liquid body under the 2D latte surface.
#
# The 2D sim is the surface (crema + milk foam). The 3D grid is the coffee
# under it, with a rigid lid at the surface. A pour that hits hard enough
# drives a jet into the 3D grid. Incompressibility makes it go down at the
# impact (a sink on the surface) and up somewhere else (sources).
# Whatever comes up carries the milk that was under the surface.
#
# Everything except the constructor and set_jet runs on the render thread,
# called from CoupledFluids2D._step.

const GpuPass = preload("res://prototype3d/gpu_pass.gd")
const FluidFields = preload("res://fluid/fluid_fields.gd")

const FLUID3D_SHADER := "res://prototype3d/shaders/fluid3d.glsl"
const EXCHANGE_SHADER := "res://prototype3d/shaders/surface_exchange.glsl"
const SPIN_SHADER := "res://prototype3d/shaders/frame_spin.glsl"

enum { MODE_FORCE, MODE_ADVECT, MODE_DIVERGENCE, MODE_JACOBI, MODE_GRADIENT }

# Grid size: x/z across the cup, y is depth
var grid := Vector3i(32, 16, 32)

# Tunables, read every step (set from the main thread; a torn read just
# means one frame of slightly mixed values)
var damping := 0.5
var buoyancy := 0.0
var milk_decay := 0.05
var jacobi_iterations := 30
var cup_taper := 0.8
var jet_coupling := 40.0
var source_gain := 1.0
var surfacing_gain := 1.0
var dilution_gain := 1.0

# Display textures (valid once the render thread has created them)
var slice_texture := Texture3DRD.new()
var source_texture := Texture2DRD.new()

# Jet parameters, written by the pour each frame
var _jet := {
	"active": false,
	"pos": Vector3.ZERO, # cells, at the surface
	"vel": Vector3.ZERO, # cells/s
	"radius": 1.5, # cells
	"penetration": 3.0, # cells
	"milk": 0.0, # milk per second
	"impact_uv": Vector2(0.5, 0.5),
	"float_source": 0.0, # 1/s, gentle pour adds volume on top
	"float_radius": 0.0005,
	"level": 1.0, # fill level, 0..1 of the rim height
	"spin_dw": 0.0, # change in mug spin rate this frame (rad/s)
}

var _fields: FluidFields
var _fluid: GpuPass
var _exchange: GpuPass
var _spin: GpuPass
var _rd: RenderingDevice
var _vel: Array[RID] = []
var _p: Array[RID] = []
var _div: RID
var _source: RID
var _jet_now := {}


func _init(fields: FluidFields) -> void:
	_fields = fields
	RenderingServer.call_on_render_thread(_create)


func set_jet(jet: Dictionary) -> void:
	_jet = _jet.merged(jet, true)


func reset() -> void:
	RenderingServer.call_on_render_thread(_clear)


# --- render thread ---------------------------------------------------------

func _create() -> void:
	_rd = RenderingServer.get_rendering_device()
	_fluid = GpuPass.new(FLUID3D_SHADER, Vector3i(4, 4, 4))
	_exchange = GpuPass.new(EXCHANGE_SHADER, Vector3i(8, 8, 1))
	_spin = GpuPass.new(SPIN_SHADER, Vector3i(8, 8, 1))
	for i in 2:
		_vel.append(_make_3d())
		_p.append(_make_3d())
	_div = _make_3d()

	var tf := RDTextureFormat.new()
	tf.format = RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT
	tf.width = int(_fields.size.x)
	tf.height = int(_fields.size.y)
	tf.usage_bits = (
		RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
		| RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
	)
	_source = _rd.texture_create(tf, RDTextureView.new(), [])
	_clear()
	slice_texture.texture_rd_rid = _vel[0]
	source_texture.texture_rd_rid = _source


func _make_3d() -> RID:
	var tf := RDTextureFormat.new()
	tf.format = RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT
	tf.texture_type = RenderingDevice.TEXTURE_TYPE_3D
	tf.width = grid.x
	tf.height = grid.y
	tf.depth = grid.z
	tf.usage_bits = (
		RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
		| RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
	)
	return _rd.texture_create(tf, RDTextureView.new(), [])


func _clear() -> void:
	for t in _vel + _p + [_div]:
		_rd.texture_clear(t, Color(0, 0, 0, 0), 0, 1, 0, 1)
	if _source.is_valid():
		_rd.texture_clear(_source, Color(0, 0, 0, 0), 0, 1, 0, 1)


func _images() -> Array:
	return [_vel[0], _vel[1], _p[0], _p[1], _div]


func _run(mode: int, delta: float) -> void:
	var j := _jet_now
	var push := PackedFloat32Array([
		mode, delta, damping, buoyancy,
		j.pos.x, j.pos.y, j.pos.z, 1.0 if j.active else 0.0,
		j.vel.x, j.vel.y, j.vel.z, j.radius,
		j.penetration, jet_coupling, j.milk, cup_taper,
		milk_decay, maxf(j.level, 0.1), j.spin_dw, 0,
	])
	_fluid.dispatch(_images(), push, grid)


func _swap_vel() -> void:
	_vel.reverse()


func _swap_p() -> void:
	_p.reverse()


# Step the 3D body. Runs before the 2D divergence is built.
func step(delta: float) -> void:
	if _fluid == null:
		return
	_jet_now = _jet
	if absf(_jet_now.spin_dw) > 0.0:
		var vel := _fields.velocity
		_spin.dispatch(
			[vel.get_texture_rd(), vel.get_write_texture_rd()],
			PackedFloat32Array([_jet_now.spin_dw]),
			Vector3i(int(vel.get_size().x), int(vel.get_size().y), 1),
		)
		vel.swap()
	_run(MODE_FORCE, delta)
	_swap_vel()
	_run(MODE_ADVECT, delta)
	_swap_vel()
	_run(MODE_DIVERGENCE, delta)
	for i in jacobi_iterations:
		_run(MODE_JACOBI, delta)
		_swap_p()
	_run(MODE_GRADIENT, delta)
	_swap_vel()
	slice_texture.texture_rd_rid = _vel[0]


# After the 2D divergence pass: turn 3D upwelling / downwelling plus the
# floating-milk source into 2D divergence.
func inject_divergence(delta: float) -> void:
	if _exchange == null:
		return
	_exchange.dispatch(
		[_vel[0], _fields.divergence.get_texture_rd(), _fields.dye.get_texture_rd(), _source],
		_exchange_push(0, delta),
		Vector3i(int(_fields.size.x), int(_fields.size.y), 1),
	)


# After dye advection: liquid surfacing from below brings its milk with it
func surface_dye(delta: float) -> void:
	if _exchange == null:
		return
	var dye_size := _fields.dye.get_size()
	_exchange.dispatch(
		[_vel[0], _fields.divergence.get_texture_rd(), _fields.dye.get_texture_rd(), _source],
		_exchange_push(1, delta),
		Vector3i(int(dye_size.x), int(dye_size.y), 1),
	)


func _exchange_push(mode: int, delta: float) -> PackedFloat32Array:
	var j := _jet_now
	return PackedFloat32Array([
		mode, delta, source_gain, surfacing_gain,
		j.impact_uv.x, j.impact_uv.y, j.float_source if j.active else 0.0, j.float_radius,
		dilution_gain, 0, 0, 0,
	])


func release() -> void:
	RenderingServer.call_on_render_thread(_free)


func _free() -> void:
	slice_texture.texture_rd_rid = RID()
	source_texture.texture_rd_rid = RID()
	if _fluid != null:
		_fluid.release()
		_exchange.release()
		_spin.release()
	for t in _vel + _p + [_div, _source]:
		if t.is_valid():
			_rd.free_rid(t)
	_vel.clear()
	_p.clear()
	_fluid = null
	_exchange = null
	_spin = null
