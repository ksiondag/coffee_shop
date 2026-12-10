extends "res://fluid/fluids2d.gd"

# AI-SLOP PROTOTYPE: Fluids2D with hooks for the 3D body underneath.
# Same pass order as Fluids2D._step, plus:
#   - step the 3D liquid first
#   - after divergence: add surface sources/sinks from the 3D flow
#   - after dye advection: liquid coming up brings milk from below

const Fluid3D = preload("res://prototype3d/fluid3d.gd")

var fluid3d: Fluid3D
var coupling_enabled := true
# When >= 0, used instead of the frame delta (recording playback)
var delta_override := -1.0


func _process(delta: float) -> void:
	if not _initialized:
		return
	var d := delta_override if delta_override >= 0.0 else delta
	RenderingServer.call_on_render_thread(_step.bind(d))


func _step(delta: float) -> void:
	var coupled := coupling_enabled and fluid3d != null
	if coupled:
		fluid3d.step(delta)

	_curl.process(delta)
	_vorticity.process(delta, fluid_fields.vorticity)
	_divergence.process(delta)
	if coupled:
		fluid3d.inject_divergence(delta)
	_pressure_decay.process(delta, fluid_fields.pressure_decay)
	_pressure.process(delta, fluid_fields.pressure_iterations)
	_gradient_subtract.process(delta)

	_velocity_advection.process(delta, fluid_fields.velocity_dissipation)
	_dye_advection.process(delta, fluid_fields.dye_dissipation)
	if coupled:
		fluid3d.surface_dye(delta)


func _exit_tree() -> void:
	if fluid3d != null:
		fluid3d.release()
		fluid3d = null
	super()
