extends Node3D

# AI-SLOP PROTOTYPE: throwaway 3D pour playground.
# Reuses FluidFields + Fluids2D. The dye texture is drawn on a disc inside the
# cup. The jug's spout is projected straight down onto that disc and splats
# into the sim.
#
# Controls:
#   mouse move        move jug (spout follows cursor over the cup)
#   hold left mouse   tilt jug / pour
#   wheel             pour height (spout above surface)
#   Q / E             rotate jug (pour direction)
#   right drag        orbit camera
#   shift + wheel     zoom camera
#   T                 toggle top-down camera
#   R                 reset coffee
#   H                 toggle tuning panel

const FluidFields = preload("res://fluid/fluid_fields.gd")
const GaussianSplat = preload("res://fluid/fluids2d/gaussian_splat.gd")

@export_group("Sim")
@export var sim_resolution: int = 128
@export var dye_resolution: int = 1024

@export_group("Pour")
# Velocity splat strength along the spout direction (texels/sec added per frame)
@export var pour_force: float = 30.0
# How much the jug's own motion pushes the fluid (1 = matches jug speed)
@export var motion_gain: float = 1.0
# Gaussian radius (same units as GaussianSplat: exp(-d^2 / r))
@export var velocity_radius: float = 0.0015
@export var dye_radius: float = 0.0003
# Dye added per second at full flow
@export var dye_rate: float = 30.0
# Above this height the milk "sinks" under the crema (less dye, more push)
@export var sink_height_low: float = 0.03
@export var sink_height_high: float = 0.15
@export var tilt_max_deg: float = 75.0
@export var tilt_pour_start_deg: float = 35.0
@export var tilt_speed_deg: float = 120.0

@export_group("Look")
@export var coffee_color: Color = Color(0.29, 0.118, 0.059)
@export var milk_color: Color = Color(0.97, 0.93, 0.85)

# Cup geometry measured from latteCup.fbx (rim at y=0.188, inner radius ~0.075)
const SURFACE_Y := 0.172
const SURFACE_RADIUS := 0.072

@onready var _fluids2d: Node = $Fluids2D
@onready var _surface: MeshInstance3D = $Cup/CoffeeSurface
@onready var _jug_rig: Node3D = $JugRig
@onready var _jug_tilt: Node3D = $JugRig/Tilt
@onready var _spout: Marker3D = $JugRig/Tilt/Spout
@onready var _stream: MeshInstance3D = $Stream
@onready var _cam_pivot: Node3D = $CameraPivot
@onready var _camera: Camera3D = $CameraPivot/Camera3D
@onready var _hud: Label = $UI/Help
@onready var _panel: Control = $UI/Panel

var _fields: FluidFields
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

	_velocity_splat = GaussianSplat.new(_fields.velocity)
	_dye_splat = GaussianSplat.new(_fields.dye)

	var mat: ShaderMaterial = _surface.material_override
	mat.set_shader_parameter("dye", _dye_texture)
	mat.set_shader_parameter("radius", SURFACE_RADIUS)
	_surface.position.y = SURFACE_Y
	_surface.mesh.size = Vector2.ONE * SURFACE_RADIUS * 2.0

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
			KEY_T:
				_top_down = not _top_down
			KEY_H:
				_panel.visible = not _panel.visible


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
	_pour(delta)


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
		_update_hud(0.0, false)
		return

	# Stream falls straight down onto the surface
	var hit := Vector3(spout.x, SURFACE_Y, spout.z)
	var height := spout.y - SURFACE_Y
	_stream.global_position = (spout + hit) * 0.5
	_stream.scale = Vector3(0.4 + flow, maxf(height, 0.001), 0.4 + flow)

	var local := _surface.to_local(hit)
	var in_cup := Vector2(local.x, local.z).length() < SURFACE_RADIUS
	_update_hud(flow, in_cup)
	if not in_cup:
		return

	var uv := Vector2(local.x, local.z) / (2.0 * SURFACE_RADIUS) + Vector2(0.5, 0.5)

	# 0 = pouring close (milk sits on top), 1 = pouring high (milk sinks, pushes)
	var sink := clampf(inverse_lerp(sink_height_low, sink_height_high, height), 0.0, 1.0)

	var forward := -_jug_rig.global_basis.x
	var dir := Vector2(forward.x, forward.z).normalized()
	# Jug motion in world m/s -> sim texels/s
	var meters_to_texels := float(sim_resolution) / (2.0 * SURFACE_RADIUS)
	var motion := Vector2(spout_velocity.x, spout_velocity.z) * meters_to_texels * motion_gain * delta
	var force := dir * pour_force * flow * (0.5 + sink) + motion
	var dye_amount := dye_rate * flow * delta * (1.0 - sink)

	RenderingServer.call_on_render_thread(_splat.bind(uv, force, dye_amount))


# Runs on the render thread so the splat lands before this frame's Fluids2D step
# (this node is above Fluids2D in the tree, like Playback).
func _splat(uv: Vector2, force: Vector2, dye_amount: float) -> void:
	_velocity_splat.process(uv, Color(force.x, force.y, 0, 0), velocity_radius)
	if dye_amount > 0.0:
		_dye_splat.process(uv, Color(dye_amount, dye_amount, dye_amount, 0), dye_radius)


func _update_hud(flow: float, in_cup: bool) -> void:
	_hud.text = (
		"LMB pour | wheel height | Q/E rotate jug | RMB orbit | shift+wheel zoom | T top-down | R reset | H panel\n"
		+ "height %.3f  tilt %.0f  flow %.2f  %s  fps %d"
		% [_pour_height, _tilt, flow, "IN CUP" if in_cup else "", Engine.get_frames_per_second()]
	)
	(_surface.material_override as ShaderMaterial).set_shader_parameter("coffee_color", coffee_color)
	(_surface.material_override as ShaderMaterial).set_shader_parameter("milk_color", milk_color)


# Quick slider panel for live tuning. [property, min, max, target object]
func _build_panel() -> void:
	var box := VBoxContainer.new()
	_panel.add_child(box)
	var rows := [
		["pour_force", 0.0, 200.0, self],
		["motion_gain", 0.0, 5.0, self],
		["velocity_radius", 0.0001, 0.01, self],
		["dye_radius", 0.00005, 0.005, self],
		["dye_rate", 0.0, 200.0, self],
		["sink_height_low", 0.0, 0.2, self],
		["sink_height_high", 0.01, 0.3, self],
		["tilt_speed_deg", 10.0, 400.0, self],
		["velocity_dissipation", 0.0, 10.0, _fields],
		["dye_dissipation", 0.0, 2.0, _fields],
		["vorticity", 0.0, 50.0, _fields],
		["pressure_decay", 0.0, 1.0, _fields],
		["pressure_iterations", 1, 60, _fields],
	]
	for row in rows:
		var prop: String = row[0]
		var target: Object = row[3]
		var label := Label.new()
		box.add_child(label)
		var slider := HSlider.new()
		slider.custom_minimum_size.x = 220
		slider.min_value = row[1]
		slider.max_value = row[2]
		slider.step = 1.0 if target.get(prop) is int else (row[2] - row[1]) / 1000.0
		slider.value = target.get(prop)
		box.add_child(slider)
		var refresh := func(v: float) -> void:
			target.set(prop, int(v) if target.get(prop) is int else v)
			label.text = "%s: %s" % [prop, str(snappedf(v, 0.00001))]
		slider.value_changed.connect(refresh)
		refresh.call(slider.value)
		# Keep sliders from eating the pour click focus
		slider.focus_mode = Control.FOCUS_NONE
