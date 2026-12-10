extends Node3D

# AI-SLOP PROTOTYPE: throwaway 3D pour playground.
#
# Two vessels with real liquid volumes:
#   Jug: milk level comes from its volume and orientation. Milk leaves when the
#        level is above the spout lip. Exit speed = sqrt(2 g h) and flow rate is
#        a weir: Q = Cd * 2/3 * sqrt(2g) * w * h^1.5 (h = milk height above the lip).
#   Mug: fills with what lands in it, spills over the rim when tilted. The latte
#        surface (2D sim) is attached to the mug, so it turns with it. Spinning
#        the mug counter-rotates the liquid in the mug's frame (inertia).
# The stream is ballistic. Its impact velocity relative to the mug decides
# float vs penetrate (see Fluid3D for the 3D body under the surface).
#
# VR (run with --xr-mode on): grip grabs the mug or jug, right B = record,
#   right A = reset, left Y = play latest recording, left X = cycle view.
# Desktop: see _help_text().
# Headless-ish replay (needs a window for the GPU sim):
#   godot --path . res://prototype3d/pour_3d.tscn -- --replay=latest --shots=/tmp/pour --quit

const FluidFields = preload("res://fluid/fluid_fields.gd")
const GaussianSplat = preload("res://fluid/fluids2d/gaussian_splat.gd")
const Fluid3D = preload("res://prototype3d/fluid3d.gd")
const Vessel = preload("res://prototype3d/vessel.gd")
const PourRecording = preload("res://prototype3d/pour_recording.gd")

const GRAVITY := 9.8
const RECORDINGS_DIR := "res://prototype3d/recordings"
const TABLE_Y := 0.9
const STREAM_SEGMENTS := 16
const VIEW_NAMES := ["latte", "sources(red)/sinks(blue)", "milk under surface"]

@export_group("Sim")
@export var sim_resolution: int = 128
@export var dye_resolution: int = 1024

@export_group("Start")
@export var jug_start_ml: float = 250.0
# A double espresso
@export var cup_start_ml: float = 60.0

@export_group("Stream")
# Effective spout width for the weir flow (m)
@export var spout_width: float = 0.012
@export var discharge_coeff: float = 0.6
# ml/s that counts as flow = 1 for jet and splat sizes
@export var reference_flow: float = 15.0
# Real 1-2 m/s impact speeds are far too fast for these grids, so scale down
@export var sim_speed_scale: float = 0.15
# How much of the jug's own motion the milk keeps when it leaves
@export var motion_gain: float = 1.0
# Spin coupling (1 = liquid fully keeps its rotation when the mug turns)
@export var spin_gain: float = 1.0

@export_group("Penetration")
# Impact speed (m/s, relative to the mug) where milk starts / fully penetrates.
# A straight drop from h gives about sqrt(2gh): 3cm=0.77, 6cm=1.08, 10cm=1.4
@export var penetrate_speed_low: float = 0.9
@export var penetrate_speed_high: float = 1.6
# How deep the jet reaches (cells per m/s of vertical impact speed)
@export var penetration_depth: float = 6.0
# Jet radius = stream radius * this, in 3D cells (min 1)
@export var jet_radius_gain: float = 2.0
@export var jet_milk_rate: float = 8.0

@export_group("Surface splat")
@export var surface_force: float = 1.0
@export var velocity_radius: float = 0.0015
@export var dye_radius: float = 0.0003
# Dye added per ml of floating milk
@export var dye_per_ml: float = 1.0
@export var float_source: float = 4.0
@export var float_source_radius: float = 0.0008

@export_group("Look")
@export var coffee_color: Color = Color(0.29, 0.118, 0.059)
@export var milk_color: Color = Color(0.97, 0.93, 0.85)

@onready var _mug: Vessel = $Mug
@onready var _jug: Vessel = $Jug
@onready var _spout: Marker3D = $Jug/Spout
@onready var _mug_surface: MeshInstance3D = $MugSurface
@onready var _slice: MeshInstance3D = $Slice
@onready var _stream: Node3D = $Stream
@onready var _fluids2d: Node = $Fluids2D
@onready var _cam_pivot: Node3D = $CameraPivot
@onready var _camera: Camera3D = $CameraPivot/Camera3D
@onready var _xr_origin: XROrigin3D = $XROrigin3D
@onready var _xr_camera: XRCamera3D = $XROrigin3D/XRCamera3D
@onready var _left: XRController3D = $XROrigin3D/LeftHand
@onready var _right: XRController3D = $XROrigin3D/RightHand
@onready var _info: Label3D = $Info
@onready var _hud: Label = $UI/Help
@onready var _panel: Control = $UI/Panel

var _fields: FluidFields
var _fluid3d: Fluid3D
var _velocity_splat: GaussianSplat
var _dye_splat: GaussianSplat
var _dye_texture := Texture2DRD.new()
var _stream_meshes: Array[MeshInstance3D] = []

var _vr := false
var _mug_rest: Transform3D
var _jug_rest: Transform3D
var _prev_mug: Transform3D
var _prev_jug: Transform3D
var _prev_spin_rate := 0.0

# Desktop controls
var _target := Vector3.ZERO
var _pour_height := 0.06
var _jug_yaw := 0.0
var _jug_tilt := 0.0
var _mug_tilt := 0.0
var _mug_spin := 0.0
var _cam_yaw := -30.0
var _cam_pitch := -35.0
var _cam_dist := 0.35
var _top_down := false
var _orbiting := false
var _follow_head := true

# VR
var _held := {} # XRController3D -> Vessel
var _grab_offset := {} # XRController3D -> Transform3D

var _view_mode := 0

# Recording / playback
var _recording: PourRecording
var _playback: PourRecording
var _play_row := 0
var _play_time := 0.0
var _shots_dir := ""
var _shot_every := 1.0
var _next_shot := 0.0
var _quit_after_replay := false

# Stats for the HUD and replay summary
var _stats := {}
var _last_hit_local := Vector3.ZERO


func _ready() -> void:
	_fields = FluidFields.new()
	_fields.initialize(
		Vector2(sim_resolution, sim_resolution), Vector2(dye_resolution, dye_resolution)
	)
	_fields.clear_to_zero()
	_fields.dye.set_texture(_dye_texture)

	# Fluids2D owns the fields and releases them on exit
	_fluids2d.fluid_fields = _fields
	_fluids2d.initialize()
	_fluid3d = Fluid3D.new(_fields)
	_fluid3d.cup_taper = _mug.taper
	_fluids2d.fluid3d = _fluid3d

	_velocity_splat = GaussianSplat.new(_fields.velocity)
	_dye_splat = GaussianSplat.new(_fields.dye)

	var mat: ShaderMaterial = _mug_surface.material_override
	mat.set_shader_parameter("dye", _dye_texture)
	mat.set_shader_parameter("sources", _fluid3d.source_texture)
	var slice_mat: ShaderMaterial = _slice.material_override
	slice_mat.set_shader_parameter("volume", _fluid3d.slice_texture)
	_slice.visible = false

	for i in STREAM_SEGMENTS:
		var m := MeshInstance3D.new()
		m.mesh = preload("res://prototype3d/stream_segment.tres")
		m.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_stream.add_child(m)
		_stream_meshes.append(m)

	_mug_rest = _mug.global_transform
	_jug_rest = _jug.global_transform
	_prev_mug = _mug_rest
	_prev_jug = _jug_rest
	_target = _mug.center_world()
	_reset_liquids(jug_start_ml, cup_start_ml)

	_setup_xr()
	_build_panel()
	_handle_cmdline.call_deferred()


func _exit_tree() -> void:
	if _velocity_splat != null:
		_velocity_splat.release()
		_dye_splat.release()
	_velocity_splat = null
	_dye_splat = null


# --- setup ------------------------------------------------------------------

func _setup_xr() -> void:
	var xr := XRServer.find_interface("OpenXR")
	_vr = xr != null and xr.is_initialized()
	_xr_origin.visible = _vr
	if _vr:
		get_viewport().use_xr = true
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
		_xr_camera.current = true
		for c: XRController3D in [_left, _right]:
			c.button_pressed.connect(_on_xr_button.bind(c))
	else:
		_camera.current = true


func _handle_cmdline() -> void:
	var args := {}
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=", true, 1)
		args[kv[0]] = kv[1] if kv.size() > 1 else ""
	if args.has("replay"):
		var path: String = args.replay
		if path == "latest" or path == "":
			path = _latest_recording()
		_shots_dir = args.get("shots", "")
		_shot_every = float(args.get("shot-every", "1.0"))
		_quit_after_replay = args.has("quit")
		if _shots_dir != "":
			DirAccess.make_dir_recursive_absolute(_shots_dir)
			_top_down = true
			_panel.visible = false
			# Jug on render layer 2, hidden from the screenshot camera
			_set_layers($Jug/Model, 2)
			_set_layers($JugSurface, 2)
			_camera.cull_mask &= ~2
		# Give the render thread a few frames to create the GPU resources
		for i in 5:
			await get_tree().process_frame
		_start_playback(load(path) if path != "" else null)


func _set_layers(n: Node, layers: int) -> void:
	if n is VisualInstance3D:
		n.layers = layers
	for c in n.get_children():
		_set_layers(c, layers)


func _reset_liquids(jug_ml: float, cup_ml: float) -> void:
	_fields.clear_to_zero()
	_fluid3d.reset()
	_jug.volume_ml = jug_ml
	_jug.spilled_ml = 0.0
	_mug.volume_ml = cup_ml
	_mug.spilled_ml = 0.0
	_prev_spin_rate = 0.0
	_stats = {
		"time": 0.0, "poured_ml": 0.0, "into_cup_ml": 0.0, "missed_ml": 0.0,
		"penetrated_ml": 0.0, "floated_ml": 0.0, "max_speed": 0.0,
		"flow": 0.0, "speed": 0.0, "angle": 0.0, "pen": 0.0,
	}


# --- input -------------------------------------------------------------------

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		match mb.button_index:
			MOUSE_BUTTON_RIGHT:
				_orbiting = mb.pressed
			MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN:
				if mb.pressed:
					var dir := -1.0 if mb.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0
					if mb.shift_pressed:
						_cam_dist = clampf(_cam_dist * (1.0 + 0.1 * dir), 0.1, 2.0)
					else:
						_pour_height = clampf(_pour_height - 0.01 * dir, -0.02, 0.3)
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if _orbiting:
			_cam_yaw -= mm.relative.x * 0.3
			_cam_pitch = clampf(_cam_pitch - mm.relative.y * 0.3, -89.0, 10.0)
		else:
			_update_target(mm.position)
	elif event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_R:
				_reset_liquids(jug_start_ml, cup_start_ml)
			KEY_T:
				_top_down = not _top_down
			KEY_H:
				_panel.visible = not _panel.visible
			KEY_V:
				_view_mode = (_view_mode + 1) % VIEW_NAMES.size()
			KEY_X:
				_slice.visible = not _slice.visible
			KEY_G:
				_fluids2d.coupling_enabled = not _fluids2d.coupling_enabled
			KEY_K:
				_toggle_recording()
			KEY_P:
				if _playback != null:
					_stop_playback()
				else:
					_start_playback(_load_latest())
			KEY_F:
				_follow_head = not _follow_head


func _on_xr_button(action: String, controller: XRController3D) -> void:
	var right := controller == _right
	match action:
		"by_button":
			if right:
				_toggle_recording()
			elif _playback != null:
				_stop_playback()
			else:
				_start_playback(_load_latest())
		"ax_button":
			if right:
				_reset_liquids(jug_start_ml, cup_start_ml)
			else:
				_view_mode = (_view_mode + 1) % VIEW_NAMES.size()


func _update_target(screen_pos: Vector2) -> void:
	var origin := _camera.project_ray_origin(screen_pos)
	var dir := _camera.project_ray_normal(screen_pos)
	var y := _mug.surface_world_y()
	var hit = Plane(Vector3.UP, y).intersects_ray(origin, dir)
	if hit != null:
		var c := _mug_rest.origin
		var flat := Vector2(hit.x - c.x, hit.z - c.z).limit_length(0.25)
		_target = Vector3(c.x + flat.x, y, c.z + flat.y)


# --- main loop -------------------------------------------------------------

func _process(delta: float) -> void:
	var dt := delta
	if _playback != null:
		dt = _playback_step()
		if _playback == null:
			return
	elif _vr:
		_vr_control()
	else:
		_desktop_control(delta)

	# The sims use the same dt, so a replay gives the same result at any frame rate
	_fluids2d.delta_override = dt
	_simulate(dt)

	if _recording != null:
		_recording.add_row(dt, _mug.global_transform, _jug.global_transform, _head_transform())

	_update_camera()
	_update_visuals()
	_update_hud()


func _head_transform() -> Transform3D:
	return _xr_camera.global_transform if _vr else _camera.global_transform


func _desktop_control(delta: float) -> void:
	if Input.is_key_pressed(KEY_Q):
		_jug_yaw += 90.0 * delta
	if Input.is_key_pressed(KEY_E):
		_jug_yaw -= 90.0 * delta
	if Input.is_key_pressed(KEY_W):
		_jug_tilt += 40.0 * delta
	if Input.is_key_pressed(KEY_S):
		_jug_tilt -= 40.0 * delta
	if Input.is_key_pressed(KEY_A):
		_mug_tilt += 30.0 * delta
	if Input.is_key_pressed(KEY_D):
		_mug_tilt -= 30.0 * delta
	if Input.is_key_pressed(KEY_Z):
		_mug_spin += 120.0 * delta
	if Input.is_key_pressed(KEY_C):
		_mug_spin -= 120.0 * delta
	_jug_tilt = clampf(_jug_tilt, 0.0, 130.0)
	_mug_tilt = clampf(_mug_tilt, -60.0, 60.0)

	# Mug: tilt about world Z, spin about its own axis, pivoting at the surface
	var pivot := _mug_rest * Vector3(0, _mug.rim_y, 0)
	var rot := Basis(Vector3.BACK, deg_to_rad(_mug_tilt)) * Basis(Vector3.UP, deg_to_rad(_mug_spin))
	_mug.global_transform = Transform3D(rot, pivot) * Transform3D(Basis.IDENTITY, -pivot) * _mug_rest

	# Jug: rotate, then translate so the spout lip sits above the target
	# (like Unity's RotationControl). Spout is on the jug's -X side, so +Z tips it.
	# Hand-held: the spout points away from the camera (handle toward you),
	# and Q/E turn it from there. The spout is the model's -X, so -90° lines it up
	# with the camera's forward.
	var view_yaw := 0.0 if _top_down else _cam_yaw
	var yaw := view_yaw - 90.0 + _jug_yaw
	var jb := Basis(Vector3.UP, deg_to_rad(yaw)) * Basis(Vector3.BACK, deg_to_rad(_jug_tilt))
	_jug.global_transform = Transform3D(jb * _jug_rest.basis, _jug_rest.origin)
	var goal := _target + Vector3(0, _pour_height, 0)
	_jug.global_position += goal - _spout.global_position


func _vr_control() -> void:
	for c: XRController3D in [_left, _right]:
		_fix_pose(c)
		var grip := c.get_float("grip")
		if not _held.has(c) and grip > 0.6:
			var best: Vessel = null
			var best_d := 0.12
			for v: Vessel in [_mug, _jug]:
				if v in _held.values():
					continue
				var d := minf(
					c.global_position.distance_to(v.grab_world()),
					c.global_position.distance_to(v.center_world()),
				)
				if d < best_d:
					best_d = d
					best = v
			if best != null:
				_held[c] = best
				_grab_offset[c] = c.global_transform.affine_inverse() * best.global_transform
		elif _held.has(c) and grip < 0.4:
			var v: Vessel = _held[c]
			# Put it back where it started
			v.global_transform = _mug_rest if v == _mug else _jug_rest
			_held.erase(c)
		if _held.has(c):
			_held[c].global_transform = c.global_transform * _grab_offset[c]


# Pose names differ between action maps and runtimes; use whichever exists
func _fix_pose(c: XRController3D) -> void:
	var t := XRServer.get_tracker(c.tracker) as XRPositionalTracker
	if t == null or t.has_pose(c.pose):
		return
	for p in ["grip", "grip_pose", "default", "default_pose", "aim", "aim_pose"]:
		if t.has_pose(p):
			c.pose = p
			return


func _haptic(v: Vessel, amplitude: float) -> void:
	if not _vr or amplitude <= 0.01:
		return
	for c in _held:
		if _held[c] == v:
			(c as XRController3D).trigger_haptic_pulse("haptic", 0.0, clampf(amplitude, 0.0, 1.0), 0.05, 0.0)


# --- liquid ------------------------------------------------------------------

func _simulate(dt: float) -> void:
	dt = maxf(dt, 1e-4)
	_stats.time += dt
	_mug.orient_liquid()
	_jug.orient_liquid()

	# Outflow over the spout lip
	var lip := _spout.position
	var h := _jug.head_m(lip)
	var out_ml := 0.0
	var exit_speed := 0.0
	if h > 0.0 and _jug.volume_ml > 0.0:
		var q := discharge_coeff * (2.0 / 3.0) * sqrt(2.0 * GRAVITY) * spout_width * pow(h, 1.5)
		out_ml = minf(q * 1e6 * dt, _jug.volume_ml)
		exit_speed = sqrt(2.0 * GRAVITY * h)
	_jug.volume_ml -= out_ml
	# The model's spout lip is only a few mm below the rim, and the rim here is
	# a plain circle. Overflow on the spout side pours out of the spout.
	var over: Array = _jug.update_level(true)
	if over[0] > 0.0:
		var rim_dir := Vector2(over[1].x, over[1].z).normalized()
		if rim_dir.dot(Vector2(lip.x, lip.z).normalized()) > 0.5:
			out_ml += over[0]
			exit_speed = maxf(exit_speed, sqrt(2.0 * GRAVITY * maxf(h, 0.005)))
		else:
			_jug.spilled_ml += over[0]
	var flow_ml_s := out_ml / dt
	_stats.flow = flow_ml_s
	_stats.poured_ml += out_ml

	var hit := {}
	var points: Array[Vector3] = []
	if out_ml > 0.0:
		var spout := _spout.global_position
		var spout_vel := (spout - _prev_jug * lip) / dt
		var dir := _jug.global_basis.orthonormalized() * Vector3.LEFT
		if dir.y > 0.0:
			dir.y = 0.0
		dir = dir.normalized()
		hit = _trace_stream(spout, dir * exit_speed + spout_vel * motion_gain, points)
	_place_stream(points, flow_ml_s)

	var in_cup: bool = hit.get("in_cup", false)
	if in_cup:
		_mug.volume_ml += out_ml
		_stats.into_cup_ml += out_ml
	else:
		_stats.missed_ml += out_ml
	_mug.update_level()

	# Mug spin rate about its own axis; a change is felt by the liquid as an
	# opposite rotation
	var rel := (_prev_mug.basis.orthonormalized().inverse() * _mug.global_basis.orthonormalized())
	var spin_rate := rel.get_euler().y / dt
	var spin_dw := (spin_rate - _prev_spin_rate) * spin_gain
	_prev_spin_rate = spin_rate

	var jet := _inactive_jet()
	jet.level = _mug.level_fraction()
	jet.spin_dw = spin_dw
	_stats.speed = 0.0
	_stats.pen = 0.0
	if in_cup and _mug.volume_ml > 5.0:
		jet = _impact(hit, out_ml, flow_ml_s, dt).merged({"level": jet.level, "spin_dw": spin_dw}, true)
	_fluid3d.set_jet(jet)
	_haptic(_jug, flow_ml_s / 40.0)

	_prev_mug = _mug.global_transform
	_prev_jug = _jug.global_transform


# Step the stream through the air. Stops at the mug's liquid (or floor) or the table.
func _trace_stream(p: Vector3, v: Vector3, points: Array[Vector3]) -> Dictionary:
	var step := 0.004
	points.append(p)
	for i in 200:
		v.y -= GRAVITY * step
		p += v * step
		var lp := _mug.to_local(p)
		var inside := _mug.liquid.is_inside(lp)
		if inside and (_mug.up_local.dot(lp) <= _mug.plane_d or lp.y <= _mug.floor_y + 0.005):
			points.append(p)
			return {"in_cup": true, "pos": p, "local": lp, "vel": v}
		if p.y < TABLE_Y:
			points.append(p)
			return {"in_cup": false}
		if i % 3 == 0:
			points.append(p)
	return {"in_cup": false}


func _impact(hit: Dictionary, out_ml: float, flow_ml_s: float, dt: float) -> Dictionary:
	var lp: Vector3 = hit.local
	_last_hit_local = lp
	var p: Vector3 = hit.pos
	# Velocity relative to the moving mug, in the mug's orientation
	var mug_point_vel := (p - _prev_mug * lp) / dt
	var mug_rot := _mug.global_basis.orthonormalized()
	var v_local: Vector3 = mug_rot.inverse() * (hit.vel - mug_point_vel)
	var speed := v_local.length()
	var pen := smoothstep(penetrate_speed_low, penetrate_speed_high, speed)
	var flow := flow_ml_s / reference_flow
	_stats.speed = speed
	_stats.max_speed = maxf(_stats.max_speed, speed)
	_stats.angle = rad_to_deg(atan2(Vector2(v_local.x, v_local.z).length(), -v_local.y))
	_stats.dir = Vector2(v_local.x, v_local.z)
	_stats.pen = pen
	_stats.penetrated_ml += out_ml * pen
	_stats.floated_ml += out_ml * (1.0 - pen)
	_haptic(_mug, flow * speed * 0.2)

	var R := _mug.inner_radius
	var uv := Vector2(lp.x, lp.z) / (2.0 * R) + Vector2(0.5, 0.5)
	var meters := 2.0 * R * _mug.model_scale()
	var cells_per_m := float(_fluid3d.grid.x) / meters
	var stream_r := sqrt(flow_ml_s * 1e-6 / (PI * maxf(speed, 0.05)))

	var sim_per_m := float(sim_resolution) / meters
	var horiz := Vector2(v_local.x, v_local.z) * sim_per_m * sim_speed_scale
	var force := horiz * surface_force * minf(flow, 2.0) * (1.0 - 0.5 * pen) * dt * 60.0
	var dye := dye_per_ml * out_ml * (1.0 - pen)
	RenderingServer.call_on_render_thread(_splat.bind(uv, force, dye))

	return {
		"active": pen > 0.0,
		"pos": Vector3(uv.x * _fluid3d.grid.x, _fluid3d.grid.y, uv.y * _fluid3d.grid.z),
		"vel": v_local * cells_per_m * sim_speed_scale * pen,
		"radius": maxf(stream_r * cells_per_m * jet_radius_gain, 1.0),
		"penetration": maxf(-v_local.y * penetration_depth * pen, 0.5),
		"milk": jet_milk_rate * minf(flow, 2.0) * pen,
		"impact_uv": uv,
		"float_source": float_source * minf(flow, 2.0) * (1.0 - pen),
		"float_radius": float_source_radius,
	}


func _inactive_jet() -> Dictionary:
	return {
		"active": false, "pos": Vector3.ZERO, "vel": Vector3.ZERO, "radius": 1.0,
		"penetration": 1.0, "milk": 0.0, "impact_uv": Vector2.ZERO,
		"float_source": 0.0, "float_radius": float_source_radius,
		"level": 1.0, "spin_dw": 0.0,
	}


# Runs on the render thread so the splat lands before this frame's Fluids2D step
func _splat(uv: Vector2, force: Vector2, dye_amount: float) -> void:
	_velocity_splat.process(uv, Color(force.x, force.y, 0, 0), velocity_radius)
	if dye_amount > 0.0:
		_dye_splat.process(uv, Color(dye_amount, dye_amount, dye_amount, 0), dye_radius)


# --- recording ---------------------------------------------------------------

func _toggle_recording() -> void:
	if _playback != null:
		return
	if _recording == null:
		_reset_liquids(jug_start_ml, cup_start_ml)
		_recording = PourRecording.new()
		_recording.created = Time.get_datetime_string_from_system()
		_recording.vr = _vr
		_recording.jug_start_ml = jug_start_ml
		_recording.cup_start_ml = cup_start_ml
		return
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(RECORDINGS_DIR))
	var stamp := Time.get_datetime_string_from_system().replace(":", "").replace("-", "").replace("T", "_")
	var path := "%s/pour_%s.res" % [RECORDINGS_DIR, stamp]
	var err := ResourceSaver.save(_recording, path)
	print("Saved %d frames (%.1fs) to %s: %s" % [
		_recording.row_count(), _recording.duration(), path, error_string(err)])
	_recording = null


func _latest_recording() -> String:
	var files := DirAccess.get_files_at(RECORDINGS_DIR)
	var recs: Array[String] = []
	for f in files:
		if f.ends_with(".res") or f.ends_with(".tres"):
			recs.append(f)
	if recs.is_empty():
		return ""
	recs.sort()
	return RECORDINGS_DIR + "/" + recs.back()


func _load_latest() -> PourRecording:
	var path := _latest_recording()
	if path == "":
		push_warning("No recordings in " + RECORDINGS_DIR)
		return null
	print("Playing ", path)
	return load(path)


func _start_playback(rec: PourRecording) -> void:
	if rec == null or rec.row_count() == 0:
		if _quit_after_replay:
			get_tree().quit(1)
		return
	_recording = null
	_held.clear()
	_reset_liquids(rec.jug_start_ml, rec.cup_start_ml)
	_playback = rec
	_play_row = 0
	_play_time = 0.0
	_next_shot = 0.0
	_prev_mug = rec.get_xform(0, PourRecording.Slot.MUG)
	_prev_jug = rec.get_xform(0, PourRecording.Slot.JUG)


func _stop_playback() -> void:
	_playback = null
	_mug.global_transform = _mug_rest
	_jug.global_transform = _jug_rest


# Applies the next recorded frame and returns its dt
func _playback_step() -> float:
	if _play_row >= _playback.row_count():
		_finish_playback()
		return 0.0
	var dt := _playback.get_dt(_play_row)
	_mug.global_transform = _playback.get_xform(_play_row, PourRecording.Slot.MUG)
	_jug.global_transform = _playback.get_xform(_play_row, PourRecording.Slot.JUG)
	if not _vr and _follow_head and _shots_dir == "":
		_cam_pivot.global_transform = Transform3D.IDENTITY
		_camera.global_transform = _playback.get_xform(_play_row, PourRecording.Slot.HEAD)
	_play_row += 1
	_play_time += dt
	if _shots_dir != "" and _play_time >= _next_shot:
		_save_shot("t%05.1f.png" % _play_time)
		_next_shot += _shot_every
	return dt


func _finish_playback() -> void:
	if _shots_dir != "":
		_save_shot("final.png")
		var f := FileAccess.open(_shots_dir.path_join("summary.txt"), FileAccess.WRITE)
		f.store_string(_summary())
		f.close()
		print(_summary())
	_stop_playback()
	if _quit_after_replay:
		# Let the last screenshot render first
		await get_tree().process_frame
		get_tree().quit()


func _save_shot(name: String) -> void:
	get_viewport().get_texture().get_image().save_png(_shots_dir.path_join(name))


func _summary() -> String:
	return (
		"time %.2fs  poured %.1fml  into cup %.1fml  missed %.1fml\n" % [
			_stats.time, _stats.poured_ml, _stats.into_cup_ml, _stats.missed_ml]
		+ "floated %.1fml  penetrated %.1fml  max impact %.2fm/s\n" % [
			_stats.floated_ml, _stats.penetrated_ml, _stats.max_speed]
		+ "jug %.1fml (spilled %.1f)  cup %.1fml (spilled %.1f)\n" % [
			_jug.volume_ml, _jug.spilled_ml, _mug.volume_ml, _mug.spilled_ml]
	)


# --- visuals -----------------------------------------------------------------

func _update_camera() -> void:
	if _vr or (_playback != null and _follow_head and _shots_dir == ""):
		return
	_cam_pivot.position = _mug_rest * Vector3(0, _mug.rim_y, 0)
	if _top_down:
		_cam_pivot.rotation_degrees = Vector3(-89.9, 0, 0)
	else:
		_cam_pivot.rotation_degrees = Vector3(_cam_pitch, _cam_yaw, 0)
	_camera.position = Vector3(0, 0, _cam_dist)
	_camera.rotation = Vector3.ZERO


func _place_stream(points: Array[Vector3], flow_ml_s: float) -> void:
	var n := points.size() - 1
	for i in STREAM_SEGMENTS:
		var m := _stream_meshes[i]
		# Spread the segments over the trajectory
		var a := int(float(i) / STREAM_SEGMENTS * n)
		var b := int(float(i + 1) / STREAM_SEGMENTS * n)
		m.visible = n > 0 and b > a
		if not m.visible:
			continue
		var from := points[a]
		var to := points[b]
		var d := to - from
		var length := maxf(d.length(), 0.0005)
		var up := d / length
		var side := up.cross(Vector3.FORWARD)
		if side.length() < 0.01:
			side = up.cross(Vector3.RIGHT)
		side = side.normalized()
		# Continuity: the stream thins as it speeds up (A = Q / v)
		var speed := length / (0.004 * maxf(b - a, 1) * 3.0)
		var r := clampf(sqrt(flow_ml_s * 1e-6 / (PI * maxf(speed, 0.1))), 0.0008, 0.01)
		var basis := Basis(side, up, side.cross(up)).orthonormalized()
		m.global_transform = Transform3D(basis * Basis.from_scale(Vector3(r, length, r)), (from + to) * 0.5)


func _update_visuals() -> void:
	var mat: ShaderMaterial = _mug_surface.material_override
	mat.set_shader_parameter("coffee_color", coffee_color)
	mat.set_shader_parameter("milk_color", milk_color)
	mat.set_shader_parameter("view_mode", _view_mode)

	if _slice.visible:
		# Cross-section through the mug axis, through the last impact, facing the viewer
		var cam := _head_transform().origin
		var local_cam := _mug.to_local(cam)
		var yaw := atan2(local_cam.x, local_cam.z)
		var normal := Vector3(sin(yaw), 0, cos(yaw))
		var offset := normal * normal.dot(Vector3(_last_hit_local.x, 0, _last_hit_local.z))
		var size := Vector3(2.0 * _mug.inner_radius, _mug.rim_y - _mug.floor_y, 1.0)
		var local := Transform3D(
			Basis(Vector3.UP, yaw) * Basis.from_scale(size),
			Vector3(0, (_mug.floor_y + _mug.rim_y) * 0.5, 0) + offset,
		)
		_slice.global_transform = _mug.global_transform * local
		var sm: ShaderMaterial = _slice.material_override
		sm.set_shader_parameter("world_to_local", _mug.global_transform.affine_inverse())
		sm.set_shader_parameter("radius", _mug.inner_radius)
		sm.set_shader_parameter("floor_y", _mug.floor_y)
		sm.set_shader_parameter("rim_y", _mug.rim_y)
		sm.set_shader_parameter("taper", _mug.taper)
		sm.set_shader_parameter("level_y", _mug.surface_local_center().y)
		sm.set_shader_parameter("level", maxf(_mug.level_fraction(), 0.1))

	_info.visible = _vr
	_info.global_position = _mug_rest * Vector3(0, _mug.rim_y, 0) + Vector3(0, 0.12, 0)
	var state := ""
	if _recording != null:
		state = "● REC %.1fs" % _recording.duration()
	elif _playback != null:
		state = "▶ PLAY %.1f / %.1fs" % [_play_time, _playback.duration()]
	_info.text = (
		"%s\njug %.0f ml   cup %.0f / %.0f ml\nflow %.1f ml/s   impact %.2f m/s @ %.0f°   pen %.2f\nview: %s"
		% [
			state, _jug.volume_ml, _mug.volume_ml, _mug.full_capacity_ml(),
			_stats.flow, _stats.speed, _stats.angle, _stats.pen, VIEW_NAMES[_view_mode],
		]
	)


func _update_hud() -> void:
	_hud.text = _help_text() + "\n" + _info.text.strip_edges() + "\n" + _summary() + "fps %d   3D coupling: %s" % [
		Engine.get_frames_per_second(), "on" if _fluids2d.coupling_enabled else "OFF"]


func _help_text() -> String:
	if _vr:
		return "VR: grip = grab mug/jug | right B record | right A reset | left Y play latest | left X view"
	return (
		"mouse move jug | wheel height | W/S tilt jug | Q/E turn jug | A/D tilt mug | Z/C spin mug\n"
		+ "RMB orbit | shift+wheel zoom | T top | V view | X slice | G coupling | R reset | H panel\n"
		+ "K record start/stop | P play latest | F follow recorded head"
	)


# Quick slider panel for live tuning. [property, min, max, target object]
func _build_panel() -> void:
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(250, 700)
	_panel.add_child(scroll)
	var box := VBoxContainer.new()
	scroll.add_child(box)
	var rows := [
		["jug_start_ml", 0.0, 600.0, self],
		["cup_start_ml", 0.0, 300.0, self],
		["spout_width", 0.002, 0.04, self],
		["discharge_coeff", 0.1, 1.0, self],
		["reference_flow", 1.0, 60.0, self],
		["sim_speed_scale", 0.01, 1.0, self],
		["motion_gain", 0.0, 2.0, self],
		["spin_gain", 0.0, 2.0, self],
		["penetrate_speed_low", 0.0, 3.0, self],
		["penetrate_speed_high", 0.1, 4.0, self],
		["penetration_depth", 0.0, 20.0, self],
		["jet_radius_gain", 0.5, 8.0, self],
		["jet_milk_rate", 0.0, 40.0, self],
		["surface_force", 0.0, 5.0, self],
		["velocity_radius", 0.0001, 0.01, self],
		["dye_radius", 0.00005, 0.005, self],
		["dye_per_ml", 0.0, 10.0, self],
		["float_source", 0.0, 30.0, self],
		["float_source_radius", 0.0001, 0.01, self],
		["jet_coupling", 0.0, 200.0, _fluid3d],
		["damping", 0.0, 5.0, _fluid3d],
		["buoyancy", -20.0, 20.0, _fluid3d],
		["milk_decay", 0.0, 2.0, _fluid3d],
		["jacobi_iterations", 1, 80, _fluid3d],
		["source_gain", 0.0, 5.0, _fluid3d],
		["surfacing_gain", 0.0, 3.0, _fluid3d],
		["dilution_gain", 0.0, 10.0, _fluid3d],
		["velocity_dissipation", 0.0, 10.0, _fields],
		["dye_dissipation", 0.0, 2.0, _fields],
		["vorticity", 0.0, 50.0, _fields],
		["pressure_decay", 0.0, 1.0, _fields],
		["pressure_iterations", 1, 60, _fields],
	]
	for row in rows:
		var prop: String = row[0]
		var target: Object = row[3]
		var is_int: bool = target.get(prop) is int
		var label := Label.new()
		box.add_child(label)
		var slider := HSlider.new()
		slider.custom_minimum_size.x = 220
		slider.min_value = row[1]
		slider.max_value = row[2]
		slider.step = 1.0 if is_int else (row[2] - row[1]) / 1000.0
		slider.value = target.get(prop)
		slider.focus_mode = Control.FOCUS_NONE
		box.add_child(slider)
		var refresh := func(v: float) -> void:
			target.set(prop, int(v) if is_int else v)
			label.text = "%s: %s" % [prop, str(snappedf(v, 0.00001))]
		slider.value_changed.connect(refresh)
		refresh.call(slider.value)
