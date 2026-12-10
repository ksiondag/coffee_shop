extends Node3D

# AI-SLOP PROTOTYPE: a container with liquid in it (mug or jug).
#
# Geometry exports are in the model's own space (the imported FBX units). The
# node's uniform scale turns that into meters. The liquid surface is always
# level in the world; in local space it's the plane dot(up_local, p) = plane_d.

const LiquidVolume = preload("res://prototype3d/liquid_volume.gd")

@export var inner_radius := 0.074
@export var floor_y := 0.096
@export var rim_y := 0.186
@export var taper := 0.78
@export var volume_ml := 60.0
@export var surface_path: NodePath
# Where a hand grabs from (model space)
@export var grab_point := Vector3.ZERO

var liquid: LiquidVolume
var up_local := Vector3.UP
var plane_d := 0.0
var spilled_ml := 0.0

var _surface: MeshInstance3D


func _ready() -> void:
	liquid = LiquidVolume.new(inner_radius, floor_y, rim_y, taper)
	_surface = get_node_or_null(surface_path)


func model_scale() -> float:
	return global_basis.get_scale().x


func ml_to_local3(ml: float) -> float:
	return ml * 1e-6 / pow(model_scale(), 3.0)


func local3_to_ml(v: float) -> float:
	return v * pow(model_scale(), 3.0) * 1e6


func full_capacity_ml() -> float:
	return local3_to_ml(liquid.total_volume())


# Re-orient the liquid after moving the vessel. Spills anything over the rim.
# Call add/remove volume between orient_liquid and update_level.
func orient_liquid() -> void:
	up_local = (global_basis.orthonormalized().inverse() * Vector3.UP).normalized()
	liquid.orient(up_local)
	plane_d = liquid.solve_d(ml_to_local3(volume_ml))


# Returns the overflow (ml) and where it went over the rim (model space).
# Spills it unless keep_overflow, then the caller decides where it goes.
func update_level(keep_overflow := false) -> Array:
	volume_ml = maxf(volume_ml, 0.0)
	var cap := local3_to_ml(liquid.volume_below(liquid.rim_d(up_local)))
	var over := 0.0
	if volume_ml > cap:
		over = volume_ml - cap
		volume_ml = cap
		if not keep_overflow:
			spilled_ml += over
	plane_d = liquid.solve_d(ml_to_local3(volume_ml))
	_update_surface()
	return [over, liquid.lowest_rim_point(up_local)]


# Point on the liquid plane nearest the middle of the vessel
func surface_local_center() -> Vector3:
	var c := Vector3(0, (floor_y + rim_y) * 0.5, 0)
	return c + up_local * (plane_d - up_local.dot(c))


func surface_world_y() -> float:
	return to_global(surface_local_center()).y


# Liquid height above a model-space point, in meters (negative = below)
func head_m(local_point: Vector3) -> float:
	return (plane_d - up_local.dot(local_point)) * model_scale()


func level_fraction() -> float:
	return clampf((surface_local_center().y - floor_y) / (rim_y - floor_y), 0.0, 1.0)


func grab_world() -> Vector3:
	return to_global(grab_point)


func center_world() -> Vector3:
	return to_global(Vector3(0, (floor_y + rim_y) * 0.5, 0))


func _update_surface() -> void:
	if _surface == null:
		return
	_surface.visible = volume_ml > 0.5
	# World-level quad through the liquid plane; the shader clips it to the
	# vessel's inside using world_to_local
	var size := 4.0 * maxf(inner_radius, rim_y - floor_y) * model_scale()
	_surface.global_transform = Transform3D(
		Basis.from_scale(Vector3(size, 1, size)), to_global(surface_local_center())
	)
	var mat := _surface.material_override as ShaderMaterial
	mat.set_shader_parameter("world_to_local", global_transform.affine_inverse())
	mat.set_shader_parameter("radius", inner_radius)
	mat.set_shader_parameter("floor_y", floor_y)
	mat.set_shader_parameter("rim_y", rim_y)
	mat.set_shader_parameter("taper", taper)
