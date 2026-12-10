extends Node3D

# AI-SLOP PROTOTYPE: throwaway 3D pour playground.
#
# 2D sim (FluidFields/Fluids2D) = the latte surface.
# 3D sim (Fluid3D, low res) = the coffee under the surface.
#
# Stream: ballistic from the spout. Exit speed grows with tilt, gravity adds
# speed with height. The impact velocity (speed + angle) decides:
#   - slow impact: milk floats. Dye goes on the surface, plus a surface
#     source (the volume added on top pushes the crema outward).
#   - fast impact: milk penetrates. A jet is driven into the 3D body along
#     the impact direction. That pulls the surface down at the impact (a sink).
#     The 3D pressure solve decides where liquid comes back up (sources), and
#     surfacing liquid brings up the milk that was carried under.
#
# Controls:
#   mouse move        move jug (spout follows cursor over the cup)
#   hold left mouse   tilt jug / pour
#   wheel             pour height (spout above surface)
#   Q / E             rotate jug (pour direction)
#   right drag        orbit camera
#   shift + wheel     zoom camera
#   T                 toggle top-down camera
#   V                 cycle surface view: latte / sources+sinks / milk under surface
#   X                 toggle 3D cross-section along the pour direction
#   C                 toggle 3D coupling (compare against plain 2D)
#   R                 reset
#   H                 toggle tuning panel

const FluidFields = preload("res://fluid/fluid_fields.gd")
const GaussianSplat = preload("res://fluid/fluids2d/gaussian_splat.gd")
const Fluid3D = preload("res://prototype3d/fluid3d.gd")

const GRAVITY := 9.8

@export_group("Sim")
@export var sim_resolution: int = 128
@export var dye_resolution: int = 1024

@export_group("Stream")
# Exit speed out of the spout (m/s) at full tilt
@export var exit_speed: float = 0.35
# Stream speed scale into sim units. The real 1-2 m/s impact speeds are far
# too fast for these grids, so they're scaled down.
@export var sim_speed_scale: float = 0.15
@export var tilt_max_deg: float = 75.0
@export var tilt_pour_start_deg: float = 35.0
@export var tilt_speed_deg: float = 120.0
@export var motion_gain: float = 1.0

@export_group("Penetration")
# Impact speed (m/s) where milk starts / fully penetrates. Speed from height
# alone is about sqrt(2gh): 3cm=0.77, 6cm=1.08, 10cm=1.4, 15cm=1.7
@export var penetrate_speed_low: float = 0.9
@export var penetrate_speed_high: float = 1.6
# How deep the jet reaches (cells per m/s of vertical impact speed)
@export var penetration_depth: float = 6.0
# Jet radius in 3D cells
@export var jet_radius: float = 1.5
# Milk carried below per second
@export var jet_milk_rate: float = 8.0

@export_group("Surface splat")
@export var surface_force: float = 1.0
@export var velocity_radius: float = 0.0015
@export var dye_radius: float = 0.0003
@export var dye_rate: float = 30.0
# Surface source (1/s) from milk floating on top
@export var float_source: float = 4.0
@export var float_source_radius: float = 0.0008

@export_group("Look")
@export var coffee_color: Color = Color(0.29, 0.118, 0.059)
@export var milk_color: Color = Color(0.97, 0.93, 0.85)

# Cup geometry measured from latteCup.fbx (rim at y=0.188, inner radius ~0.075,
# floor at ~0.096)
const SURFACE_Y := 0.172
const SURFACE_RADIUS := 0.072
const BOTTOM_Y := 0.096

@onready var _fluids2d: Node = $Fluids2D
@onready var _surface: MeshInstance3D = $Cup/CoffeeSurface
@onready var _slice: MeshInstance3D = $Cup/Slice
@onready var _jug_rig: Node3D = $JugRig
@onready var _jug_tilt: Node3D = $JugRig/Tilt
@onready var _spout: Marker3D = $JugRig/Tilt/Spout
@onready var _stream: MeshInstance3D = $Stream
@onready var _cam_pivot: Node3D = $CameraPivot
@onready var _camera: Camera3D = $CameraPivot/Camera3D
@onready var _hud: Label = $UI/Help
@onready var _panel: Control = $UI/Panel

var _fields: FluidFields
var _fluid3d: Fluid3D
var _velocity_splat: GaussianSplat
var _dye_splat: GaussianSplat
var _dye_texture := Texture2DRD.new()

var _target := Vector3(0, SURFACE_Y, 0)
var _pour_height := 0.06
var _jug_yaw := 0.0
var _tilt := 0.0
var _pouring := false
var _last_spout := Vector3.ZERO
var _cam_yaw := -30.0
var _cam_pitch := -40.0
var _cam_dist := 0.55
var _top_down := false
var _orbiting := false
var _view_mode := 0
const VIEW_NAMES := ["latte", "sources(red)/sinks(blue)", "milk under surface"]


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
	_fluid3d.cup_taper = 1.0 - pow((0.034 / SURFACE_RADIUS), 2.0)
	_fluids2d.fluid3d = _fluid3d

	_velocity_splat = GaussianSplat.new(_fields.velocity)
	_dye_splat = GaussianSplat.new(_fields.dye)

	var mat: ShaderMaterial = _surface.material_override
	mat.set_shader_parameter("dye", _dye_texture)
	mat.set_shader_parameter("sources", _fluid3d.source_texture)
	_surface.position.y = SURFACE_Y
	_surface.mesh.size = Vector2.ONE * SURFACE_RADIUS * 2.0

	var slice_mat: ShaderMaterial = _slice.material_override
	slice_mat.set_shader_parameter("volume", _fluid3d.slice_texture)
	slice_mat.set_shader_parameter("cup_radius", SURFACE_RADIUS)
	slice_mat.set_shader_parameter("surface_y", SURFACE_Y)
	slice_mat.set_shader_parameter("bottom_y", BOTTOM_Y)
	slice_mat.set_shader_parameter("cup_taper", _fluid3d.cup_taper)
	_slice.mesh.size = Vector2(SURFACE_RADIUS * 2.0, SURFACE_Y - BOTTOM_Y)
	_slice.visible = false

	_build_panel()
	_update_jug(0.0)
	_last_spout = _spout.global_position


func _exit_tree() -> void:
	if _velocity_splat != null:
		_velocity_splat.release()
		_dye_splat.release()
	_velocity_splat = null
	_dye_splat = null


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		match mb.button_index:
			MOUSE_BUTTON_LEFT:
				_pouring = mb.pressed
			MOUSE_BUTTON_RIGHT:
				_orbiting = mb.pressed
			MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN:
				if mb.pressed:
					var dir := -1.0 if mb.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0
					if mb.shift_pressed:
						_cam_dist = clampf(_cam_dist * (1.0 + 0.1 * dir), 0.15, 2.0)
					else:
						_pour_height = clampf(_pour_height - 0.01 * dir, 0.005, 0.3)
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
				_fields.clear_to_zero()
				_fluid3d.reset()
			KEY_T:
				_top_down = not _top_down
			KEY_H:
				_panel.visible = not _panel.visible
			KEY_V:
				_view_mode = (_view_mode + 1) % VIEW_NAMES.size()
			KEY_X:
				_slice.visible = not _slice.visible
			KEY_C:
				_fluids2d.coupling_enabled = not _fluids2d.coupling_enabled


func _update_target(screen_pos: Vector2) -> void:
	var origin := _camera.project_ray_origin(screen_pos)
	var dir := _camera.project_ray_normal(screen_pos)
	var hit = Plane(Vector3.UP, SURFACE_Y).intersects_ray(origin, dir)
	if hit != null:
		var flat := Vector2(hit.x, hit.z).limit_length(0.25)
		_target = Vector3(flat.x, SURFACE_Y, flat.y)


func _process(delta: float) -> void:
	if Input.is_key_pressed(KEY_Q):
		_jug_yaw += 90.0 * delta
	if Input.is_key_pressed(KEY_E):
		_jug_yaw -= 90.0 * delta

	var tilt_goal := tilt_max_deg if _pouring else 0.0
	_tilt = move_toward(_tilt, tilt_goal, tilt_speed_deg * delta)

	_update_camera()
	_update_jug(delta)
	# Cross-section follows the pour direction, through the impact point
	_slice.rotation_degrees = Vector3(0, _jug_yaw, 0)
	_slice.position = Vector3(0, (SURFACE_Y + BOTTOM_Y) * 0.5, 0)
	var normal := _slice.global_basis.z
	_slice.position += normal * normal.dot(Vector3(_target.x, 0, _target.z))
	_pour(delta)

	var mat: ShaderMaterial = _surface.material_override
	mat.set_shader_parameter("coffee_color", coffee_color)
	mat.set_shader_parameter("milk_color", milk_color)
	mat.set_shader_parameter("view_mode", _view_mode)


func _update_camera() -> void:
	_cam_pivot.position = Vector3(0, SURFACE_Y, 0)
	if _top_down:
		_cam_pivot.rotation_degrees = Vector3(-89.9, 0, 0)
	else:
		_cam_pivot.rotation_degrees = Vector3(_cam_pitch, _cam_yaw, 0)
	_camera.position = Vector3(0, 0, _cam_dist)


# Like Unity's RotationControl: rotate, then translate so the spout sits at the
# target, pour_height above the surface.
func _update_jug(_delta: float) -> void:
	_jug_rig.rotation_degrees = Vector3(0, _jug_yaw, 0)
	# Spout is on the jug's -X side, so +Z rotation tips it down
	_jug_tilt.rotation_degrees = Vector3(0, 0, _tilt)
	var spout := _spout.global_position
	var goal := _target + Vector3(0, _pour_height, 0)
	_jug_rig.global_position += goal - spout


func _flow() -> float:
	return clampf(inverse_lerp(tilt_pour_start_deg, tilt_max_deg, _tilt), 0.0, 1.0)


func _pour(delta: float) -> void:
	var spout := _spout.global_position
	var spout_velocity := (spout - _last_spout) / maxf(delta, 1e-4)
	_last_spout = spout

	var flow := _flow()
	_stream.visible = flow > 0.0
	if flow <= 0.0:
		_fluid3d.set_jet(_inactive_jet())
		_update_hud(flow, false, Vector3.ZERO, 0.0)
		return

	# Ballistic stream: leaves along the spout direction, plus jug motion
	var forward := -_jug_rig.global_basis.x
	forward.y = 0.0
	forward = forward.normalized()
	var v0 := forward * exit_speed * flow + spout_velocity * motion_gain
	var height := maxf(spout.y - SURFACE_Y, 0.0)
	# Solve height = -v0.y t + g t^2 / 2 for the fall time
	var t := (v0.y + sqrt(v0.y * v0.y + 2.0 * GRAVITY * height)) / GRAVITY
	var hit := spout + v0 * t + Vector3(0, -0.5 * GRAVITY * t * t, 0)
	hit.y = SURFACE_Y
	var impact := v0 + Vector3(0, -GRAVITY * t, 0)
	_place_stream(spout, hit, flow)

	var local := _surface.to_local(hit)
	var in_cup := Vector2(local.x, local.z).length() < SURFACE_RADIUS
	var speed := impact.length()
	# 0 = milk floats on top, 1 = milk penetrates under the crema
	var pen := smoothstep(penetrate_speed_low, penetrate_speed_high, speed)
	_update_hud(flow, in_cup, impact, pen)
	if not in_cup:
		_fluid3d.set_jet(_inactive_jet())
		return

	var uv := Vector2(local.x, local.z) / (2.0 * SURFACE_RADIUS) + Vector2(0.5, 0.5)

	# Into the 3D body (cells/s)
	var cells_per_m := float(_fluid3d.grid.x) / (2.0 * SURFACE_RADIUS)
	var jet_vel := impact * cells_per_m * sim_speed_scale
	_fluid3d.set_jet({
		"active": pen > 0.0,
		"pos": Vector3(uv.x * _fluid3d.grid.x, _fluid3d.grid.y, uv.y * _fluid3d.grid.z),
		"vel": jet_vel * pen,
		"radius": jet_radius * (0.5 + 0.5 * flow),
		"penetration": maxf(-impact.y * penetration_depth * pen, 0.5),
		"milk": jet_milk_rate * flow * pen,
		"impact_uv": uv,
		"float_source": float_source * flow * (1.0 - pen),
		"float_radius": float_source_radius,
	})

	# On the surface: the horizontal part of the impact drags the crema
	var sim_per_m := float(sim_resolution) / (2.0 * SURFACE_RADIUS)
	var horiz := Vector2(impact.x, impact.z) * sim_per_m * sim_speed_scale
	var force := horiz * surface_force * flow * (1.0 - 0.5 * pen) * delta * 60.0
	var dye_amount := dye_rate * flow * delta * (1.0 - pen)
	RenderingServer.call_on_render_thread(_splat.bind(uv, force, dye_amount))


func _inactive_jet() -> Dictionary:
	return {
		"active": false, "pos": Vector3.ZERO, "vel": Vector3.ZERO, "radius": 1.0,
		"penetration": 1.0, "milk": 0.0, "impact_uv": Vector2.ZERO,
		"float_source": 0.0, "float_radius": float_source_radius,
	}


func _place_stream(from: Vector3, to: Vector3, flow: float) -> void:
	var mid := (from + to) * 0.5
	var dir := to - from
	var length := maxf(dir.length(), 0.001)
	var up := dir / length
	var side := up.cross(Vector3.FORWARD)
	if side.length() < 0.01:
		side = up.cross(Vector3.RIGHT)
	side = side.normalized()
	var b := Basis(side, up, side.cross(up)).orthonormalized()
	var w := 0.4 + flow
	_stream.global_transform = Transform3D(b * Basis.from_scale(Vector3(w, length, w)), mid)


# Runs on the render thread so the splat lands before this frame's Fluids2D step
# (this node is above Fluids2D in the tree, like Playback).
func _splat(uv: Vector2, force: Vector2, dye_amount: float) -> void:
	_velocity_splat.process(uv, Color(force.x, force.y, 0, 0), velocity_radius)
	if dye_amount > 0.0:
		_dye_splat.process(uv, Color(dye_amount, dye_amount, dye_amount, 0), dye_radius)


func _update_hud(flow: float, in_cup: bool, impact: Vector3, pen: float) -> void:
	var angle := rad_to_deg(atan2(Vector2(impact.x, impact.z).length(), -impact.y)) if flow > 0 else 0.0
	_hud.text = (
		"LMB pour | wheel height | Q/E rotate | RMB orbit | shift+wheel zoom | T top | V view | X slice | C coupling | R reset | H panel\n"
		+ "height %.3f  tilt %.0f  flow %.2f  impact %.2f m/s @ %.0f° from vertical  penetration %.2f  %s\n"
		% [_pour_height, _tilt, flow, impact.length(), angle, pen, "IN CUP" if in_cup else ""]
		+ "view: %s   3D coupling: %s   fps %d"
		% [VIEW_NAMES[_view_mode], "on" if _fluids2d.coupling_enabled else "OFF", Engine.get_frames_per_second()]
	)


# Quick slider panel for live tuning. [property, min, max, target object]
func _build_panel() -> void:
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(250, 700)
	_panel.add_child(scroll)
	var box := VBoxContainer.new()
	scroll.add_child(box)
	var rows := [
		["exit_speed", 0.0, 2.0, self],
		["sim_speed_scale", 0.01, 1.0, self],
		["motion_gain", 0.0, 5.0, self],
		["penetrate_speed_low", 0.0, 3.0, self],
		["penetrate_speed_high", 0.1, 4.0, self],
		["penetration_depth", 0.0, 20.0, self],
		["jet_radius", 0.5, 5.0, self],
		["jet_milk_rate", 0.0, 40.0, self],
		["surface_force", 0.0, 5.0, self],
		["velocity_radius", 0.0001, 0.01, self],
		["dye_radius", 0.00005, 0.005, self],
		["dye_rate", 0.0, 200.0, self],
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
